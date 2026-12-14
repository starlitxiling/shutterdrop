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
/// of native multi-brand camera RAW files (`.NEF`, `.NRW`, `.ARW`, `.SRF`,
/// `.SR2`, `.CR3`, `.CR2`, `.CRW`, `.RAF`, `.3FR`, `.FFF`, `.DNG`, `.RW2`,
/// `.ORF`, `.PEF`, `.RWL`, `.SRW`, `.X3F`, `.IIQ`, `.GPR`) or plain `.JPG`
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
          final label = _rawLabel(filename, fallback: 'Fujifilm RAF');
          return ExtractedPreview(
            jpegBytes: Uint8List.fromList(slice),
            sourceLabel: '$label 内嵌高清预览',
            exif: ExifParser.parse(slice),
          );
        }
      }
    }

    // 3. Canon .CR3 (ISO BMFF "ftyp" + recursive PRVW / THMB + CMT1/CMT2 EXIF)
    CameraExifInfo? cr3Exif;
    if (bytes.length >= 24 && _matchesAsciiAt(bytes, 4, 'ftyp')) {
      cr3Exif = ExifParser.parseCr3(bytes);
      final cr3Box = _extractCr3PreviewBox(bytes);
      if (cr3Box != null) {
        final label = _rawLabel(filename, fallback: 'Canon CR3');
        return ExtractedPreview(
          jpegBytes: cr3Box.jpegBytes,
          sourceLabel: '$label ${cr3Box.boxKind} 内嵌预览',
          exif: ExifParser.merge(cr3Exif, ExifParser.parse(cr3Box.jpegBytes)),
        );
      }
    }

    // 4. TIFF-based RAW (.NEF, .NRW, .ARW, .SR2, .CR2, .3FR, .FFF, .DNG, .RWL, .PEF, .IIQ, .RW2, .ORF)
    final tiffExif = ExifParser.parseTiff(bytes);
    final tiffSlice = _extractTiffPreview(bytes);
    if (tiffSlice != null) {
      final label = _rawLabel(filename, fallback: 'RAW');
      return ExtractedPreview(
        jpegBytes: tiffSlice,
        sourceLabel: '$label 内嵌高清预览',
        exif: ExifParser.merge(tiffExif, ExifParser.parse(tiffSlice)),
      );
    }

    // 5. Fallback segment-aware scan for the largest valid JPEG SOI..EOI slice
    final scanned = _scanLargestJpeg(bytes);
    if (scanned != null) {
      final label = _rawLabel(filename, fallback: 'RAW');
      return ExtractedPreview(
        jpegBytes: scanned,
        sourceLabel: '$label 内嵌预览',
        exif: ExifParser.merge(
          tiffExif ?? cr3Exif,
          ExifParser.parse(scanned),
        ),
      );
    }

    return null;
  }

  static ({Uint8List jpegBytes, String boxKind})? _extractCr3PreviewBox(
    Uint8List bytes,
  ) {
    final view = ByteData.sublistView(bytes);
    Uint8List? bestPrvw;
    Uint8List? bestThmb;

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
        if (_matchesAsciiAt(bytes, typeOffset, 'PRVW')) {
          if (payloadStart < boxEnd) {
            final inner = Uint8List.sublistView(bytes, payloadStart, boxEnd);
            final found = _scanLargestJpeg(inner);
            if (found != null &&
                (bestPrvw == null || found.length > bestPrvw!.length)) {
              bestPrvw = found;
            }
          }
        } else if (_matchesAsciiAt(bytes, typeOffset, 'THMB')) {
          if (payloadStart < boxEnd) {
            final inner = Uint8List.sublistView(bytes, payloadStart, boxEnd);
            final found = _scanLargestJpeg(inner);
            if (found != null &&
                (bestThmb == null || found.length > bestThmb!.length)) {
              bestThmb = found;
            }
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
    if (bestPrvw != null) {
      return (jpegBytes: bestPrvw!, boxKind: 'PRVW');
    }
    if (bestThmb != null) {
      return (jpegBytes: bestThmb!, boxKind: 'THMB');
    }
    return null;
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

  static Uint8List? _extractTiffPreview(Uint8List bytes) {
    if (bytes.length < 8) return null;
    final b0 = bytes[0];
    final b1 = bytes[1];
    final b2 = bytes[2];
    final b3 = bytes[3];

    final isLe = b0 == 0x49 &&
        b1 == 0x49 &&
        ((b2 == 0x2A && b3 == 0x00) || // Standard TIFF-LE
            (b2 == 0x55 && b3 == 0x00) || // Panasonic RW2
            (b2 == 0x52 && b3 == 0x4F) || // Olympus ORF ("II RO")
            (b2 == 0x53 && b3 == 0x52) || // Olympus ORF ("II RS" LE)
            (b2 == 0x52 && b3 == 0x53)); // Olympus ORF ("II RS" ASCII)
    final isBe = b0 == 0x4D && b1 == 0x4D && b2 == 0x00 && b3 == 0x2A;
    if (!isLe && !isBe) return null;

    final endian = isLe ? Endian.little : Endian.big;
    final view = ByteData.sublistView(bytes);
    final ifd0Offset = view.getUint32(4, endian);
    if (ifd0Offset < 8 || ifd0Offset + 2 > bytes.length) return null;

    final queue = <({int offset, bool isMainChain})>[
      (offset: ifd0Offset, isMainChain: true),
    ];
    final visited = <int>{};
    var mainChainCount = 0;
    const maxMainIfds = 16;
    const maxTotalIfds = 48;

    int? bestStart;
    int? bestEnd;

    void considerCandidate(int offset, int length) {
      if (offset <= 0 || length <= 16 || offset + length > bytes.length) return;
      if (bytes[offset] != 0xFF || bytes[offset + 1] != 0xD8) return;

      var end = offset + length;
      if (bytes[end - 2] != 0xFF || bytes[end - 1] != 0xD9) {
        final parsedEnd = _findJpegEnd(bytes, offset, maxEnd: end);
        if (parsedEnd == null || parsedEnd - offset <= 16) return;
        end = parsedEnd;
      }

      final candidateLen = end - offset;
      if (bestStart == null || candidateLen > (bestEnd! - bestStart!)) {
        bestStart = offset;
        bestEnd = end;
      }
    }

    int readScalarValue(int pos, int type, int valCount) {
      if (valCount == 1) {
        if (type == 3) return view.getUint16(pos + 8, endian);
        return view.getUint32(pos + 8, endian);
      }
      if (valCount > 1) {
        final arrOffset = view.getUint32(pos + 8, endian);
        if (type == 3 && arrOffset + 2 <= bytes.length) {
          return view.getUint16(arrOffset, endian);
        }
        if (type == 4 && arrOffset + 4 <= bytes.length) {
          return view.getUint32(arrOffset, endian);
        }
      }
      return 0;
    }

    int readSumValue(int pos, int type, int valCount) {
      if (valCount == 1) {
        if (type == 3) return view.getUint16(pos + 8, endian);
        return view.getUint32(pos + 8, endian);
      }
      if (valCount > 1 && valCount <= 64) {
        final arrOffset = view.getUint32(pos + 8, endian);
        var sum = 0;
        if (type == 3 && arrOffset + valCount * 2 <= bytes.length) {
          for (var k = 0; k < valCount; k++) {
            sum += view.getUint16(arrOffset + k * 2, endian);
          }
          return sum;
        }
        if (type == 4 && arrOffset + valCount * 4 <= bytes.length) {
          for (var k = 0; k < valCount; k++) {
            sum += view.getUint32(arrOffset + k * 4, endian);
          }
          return sum;
        }
      }
      return 0;
    }

    var cursor = 0;
    while (cursor < queue.length && visited.length < maxTotalIfds) {
      final entry = queue[cursor++];
      final ifdOffset = entry.offset;
      if (ifdOffset < 8 || ifdOffset + 2 > bytes.length) continue;
      if (!visited.add(ifdOffset)) continue;
      if (entry.isMainChain) {
        mainChainCount++;
      }

      final count = view.getUint16(ifdOffset, endian);
      var previewOffset = 0;
      var previewLength = 0;
      var jpgFromRawOffset = 0;
      var jpgFromRawLength = 0;
      var stripOffset = 0;
      var stripByteCount = 0;
      var compression = 0;

      var pos = ifdOffset + 2;
      for (var i = 0; i < count && pos + 12 <= bytes.length; i++, pos += 12) {
        final tag = view.getUint16(pos, endian);
        final type = view.getUint16(pos + 2, endian);
        final valCount = view.getUint32(pos + 4, endian);

        switch (tag) {
          case 0x002E: // JpgFromRaw (Panasonic RW2)
            if (valCount > 16) {
              jpgFromRawOffset = view.getUint32(pos + 8, endian);
              jpgFromRawLength = valCount;
            }
          case 0x0103: // Compression
            if (type == 3 && valCount >= 1) {
              compression = view.getUint16(pos + 8, endian);
            }
          case 0x0111: // StripOffsets
            stripOffset = readScalarValue(pos, type, valCount);
          case 0x0117: // StripByteCounts
            stripByteCount = readSumValue(pos, type, valCount);
          case 0x014A: // SubIFDs
            if (valCount == 1) {
              final subOff = view.getUint32(pos + 8, endian);
              if (subOff >= 8 && subOff < bytes.length && !visited.contains(subOff)) {
                queue.add((offset: subOff, isMainChain: false));
              }
            } else if (valCount > 1) {
              final arrOffset = view.getUint32(pos + 8, endian);
              final subLimit = valCount < 16 ? valCount : 16;
              for (var k = 0; k < subLimit; k++) {
                final itemPos = arrOffset + k * 4;
                if (itemPos + 4 > bytes.length) break;
                final subOff = view.getUint32(itemPos, endian);
                if (subOff >= 8 &&
                    subOff < bytes.length &&
                    !visited.contains(subOff)) {
                  queue.add((offset: subOff, isMainChain: false));
                }
              }
            }
          case 0x0201: // JPEGInterchangeFormat
            previewOffset = view.getUint32(pos + 8, endian);
          case 0x0202: // JPEGInterchangeFormatLength
            previewLength = view.getUint32(pos + 8, endian);
        }
      }

      considerCandidate(previewOffset, previewLength);
      considerCandidate(jpgFromRawOffset, jpgFromRawLength);
      if (stripOffset > 0 &&
          stripByteCount > 16 &&
          stripOffset + 2 <= bytes.length &&
          (compression == 6 ||
              compression == 7 ||
              (bytes[stripOffset] == 0xFF && bytes[stripOffset + 1] == 0xD8))) {
        considerCandidate(stripOffset, stripByteCount);
      }

      if (entry.isMainChain &&
          mainChainCount < maxMainIfds &&
          pos + 4 <= bytes.length) {
        final nextIfdOffset = view.getUint32(pos, endian);
        if (nextIfdOffset >= 8 &&
            nextIfdOffset < bytes.length &&
            !visited.contains(nextIfdOffset)) {
          queue.add((offset: nextIfdOffset, isMainChain: true));
        }
      }
    }

    if (bestStart != null && bestEnd != null) {
      return Uint8List.fromList(
        Uint8List.sublistView(bytes, bestStart!, bestEnd!),
      );
    }
    return null;
  }

  /// Segment-length-aware JPEG scanner. Parses marker segment lengths (APPn,
  /// DQT, DHT, SOFn, COM, DRI, etc.) so embedded APP1 EXIF thumbnails never
  /// prematurely truncate a full-resolution preview, and skips `0xFF 0x00`
  /// byte stuffing and `0xFF 0xD0..0xD7` restart markers in SOS entropy data.
  static Uint8List? _scanLargestJpeg(Uint8List bytes) {
    Uint8List? best;
    var i = 0;
    final limit = bytes.length - 4;
    var failedEntropyScans = 0;
    const maxFailedEntropyScans = 64;

    while (i < limit) {
      if (bytes[i] == 0xFF &&
          bytes[i + 1] == 0xD8 &&
          bytes[i + 2] == 0xFF &&
          _isValidInitialJpegMarker(bytes[i + 3])) {
        final end = _findJpegEnd(bytes, i);
        if (end != null && end - i > 16) {
          if (best == null || (end - i) > best.length) {
            best = Uint8List.fromList(Uint8List.sublistView(bytes, i, end));
          }
          i = end;
          continue;
        }
        failedEntropyScans++;
        if (failedEntropyScans >= maxFailedEntropyScans && best != null) {
          break;
        }
      }
      i++;
    }
    return best;
  }

  static bool _isValidInitialJpegMarker(int marker) {
    return (marker >= 0xE0 && marker <= 0xEF) || // APP0..APP15
        marker == 0xDB || // DQT
        marker == 0xC4 || // DHT
        marker == 0xFE || // COM
        marker == 0xDD || // DRI
        (marker >= 0xC0 && marker <= 0xCF && marker != 0xC8); // SOF0..SOF15
  }

  /// Walks a JPEG starting at [start] (`0xFF 0xD8`) using segment lengths and
  /// entropy-coded scan rules, returning the exclusive end offset right after
  /// `0xFF 0xD9` (EOI), or `null` if invalid/truncated.
  static int? _findJpegEnd(Uint8List bytes, int start, {int? maxEnd}) {
    final endLimit = maxEnd ?? bytes.length;
    if (start + 4 > endLimit ||
        bytes[start] != 0xFF ||
        bytes[start + 1] != 0xD8) {
      return null;
    }

    var pos = start + 2;
    while (pos + 1 < endLimit) {
      if (bytes[pos] != 0xFF) return null;
      while (pos < endLimit && bytes[pos] == 0xFF) {
        pos++;
      }
      if (pos >= endLimit) return null;

      final marker = bytes[pos++];
      if (marker == 0xD9) {
        // EOI
        return pos;
      }
      if (marker == 0x00 || marker == 0xD8) {
        return null;
      }
      if (marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7)) {
        // Standalone marker (TEM, RST0..RST7)
        continue;
      }

      // Variable-length segment (APPn, DQT, DHT, SOFn, COM, DRI, SOS, etc.)
      if (pos + 2 > endLimit) return null;
      final segLen = (bytes[pos] << 8) | bytes[pos + 1];
      if (segLen < 2 || pos + segLen > endLimit) return null;
      pos += segLen;

      if (marker == 0xDA) {
        // SOS: scan entropy-coded data skipping 0xFF 0x00 stuffing & RSTn.
        while (pos < endLimit) {
          if (bytes[pos] != 0xFF) {
            pos++;
            continue;
          }
          var next = pos + 1;
          while (next < endLimit && bytes[next] == 0xFF) {
            next++;
          }
          if (next >= endLimit) return null;

          final m2 = bytes[next];
          if (m2 == 0x00 || (m2 >= 0xD0 && m2 <= 0xD7)) {
            pos = next + 1;
            continue;
          }
          if (m2 == 0xD9) {
            return next + 1;
          }
          // Another marker follows this scan (e.g. progressive SOS/DHT or COM).
          pos = next - 1;
          break;
        }
      }
    }
    return null;
  }

  /// Scans JPEG `SOF0` / `SOF1` / `SOF2` / `SOF3` frame headers without full
  /// pixel decoding to read exact image dimensions in microseconds.
  static ({int width, int height})? readJpegDimensions(Uint8List bytes) {
    if (bytes.length < 12 || bytes[0] != 0xFF || bytes[1] != 0xD8) {
      return null;
    }
    var pos = 2;
    while (pos + 4 <= bytes.length) {
      while (pos < bytes.length && bytes[pos] == 0xFF) {
        pos++;
      }
      if (pos >= bytes.length) return null;
      final marker = bytes[pos++];
      if (marker == 0xD9 || marker == 0xDA) return null; // EOI or SOS
      if (marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7)) {
        continue; // Standalone markers without length
      }
      if (pos + 2 > bytes.length) return null;
      final segLen = (bytes[pos] << 8) | bytes[pos + 1];
      if (segLen < 2 || pos + segLen > bytes.length) return null;

      final isSof = marker == 0xC0 ||
          marker == 0xC1 ||
          marker == 0xC2 ||
          marker == 0xC3 ||
          marker == 0xC5 ||
          marker == 0xC6 ||
          marker == 0xC7 ||
          marker == 0xC9 ||
          marker == 0xCA ||
          marker == 0xCB;
      if (isSof && segLen >= 7 && pos + 7 <= bytes.length) {
        final height = (bytes[pos + 3] << 8) | bytes[pos + 4];
        final width = (bytes[pos + 5] << 8) | bytes[pos + 6];
        if (width > 0 && height > 0) {
          return (width: width, height: height);
        }
        return null;
      }
      pos += segLen;
    }
    return null;
  }

  /// Validates that a camera preview stream is a genuine high-res 2K preview
  /// (e.g. Nikon `0x90C4` ~1620px / 300–500 KB) rather than a `160x120` (~12 KB)
  /// postage-stamp fallback thumbnail.
  static bool meetsFast2kPreviewQuality(
    Uint8List bytes, {
    int minLongEdge = 960,
    int minBytes = 45 * 1024,
  }) {
    if (bytes.length < minBytes) return false;
    final dims = readJpegDimensions(bytes);
    if (dims == null) return false;
    final longEdge = dims.width >= dims.height ? dims.width : dims.height;
    return longEdge >= minLongEdge;
  }

  static String _rawLabel(String? filename, {required String fallback}) {
    if (filename == null || filename.trim().isEmpty) return fallback;
    final dot = filename.lastIndexOf('.');
    if (dot < 0 || dot >= filename.length - 1) return fallback;
    return CameraMediaItem.describeRawFormat(filename);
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
