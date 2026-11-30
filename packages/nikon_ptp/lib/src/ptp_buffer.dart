import 'dart:convert';
import 'dart:typed_data';

/// Error thrown when PTP / PTP-IP binary frames cannot be parsed or violate protocol invariants.
class PtpProtocolException implements Exception {
  PtpProtocolException(this.message);
  final String message;

  @override
  String toString() => 'PtpProtocolException: $message';
}

/// Little-endian binary writer for PTP and PTP/IP datasets.
class PtpWriter {
  static const int _twoPow32 = 0x100000000;
  static const int _uint32Mask = 0xFFFFFFFF;

  PtpWriter([int initialCapacity = 128])
      : _buffer = Uint8List(initialCapacity) {
    _view = ByteData.sublistView(_buffer);
  }

  Uint8List _buffer;
  late ByteData _view;
  int _length = 0;

  int get length => _length;

  void _ensureCapacity(int extra) {
    final required = _length + extra;
    if (required <= _buffer.length) return;
    var nextCap = _buffer.length * 2;
    while (nextCap < required) {
      nextCap *= 2;
    }
    final next = Uint8List(nextCap);
    next.setRange(0, _length, _buffer);
    _buffer = next;
    _view = ByteData.sublistView(_buffer);
  }

  void writeUint8(int value) {
    _ensureCapacity(1);
    _buffer[_length] = value & 0xFF;
    _length += 1;
  }

  void writeUint16(int value) {
    _ensureCapacity(2);
    _view.setUint16(_length, value & 0xFFFF, Endian.little);
    _length += 2;
  }

  void writeInt16(int value) {
    _ensureCapacity(2);
    _view.setInt16(_length, value, Endian.little);
    _length += 2;
  }

  void writeUint32(int value) {
    _ensureCapacity(4);
    _view.setUint32(_length, value & 0xFFFFFFFF, Endian.little);
    _length += 4;
  }

  void writeInt32(int value) {
    _ensureCapacity(4);
    _view.setInt32(_length, value, Endian.little);
    _length += 4;
  }

  void writeUint64(int value) {
    _ensureCapacity(8);
    // Split into two 32-bit little-endian writes: ByteData.setUint64 throws
    // UnsupportedError when compiled with dart2js (Flutter Web).
    final int low;
    final int high;
    if (value >= 0) {
      high = (value ~/ _twoPow32) % _twoPow32;
      low = value % _twoPow32;
    } else {
      final unsigned = BigInt.from(value).toUnsigned(64);
      final mask = BigInt.from(_uint32Mask);
      low = (unsigned & mask).toInt();
      high = ((unsigned >> 32) & mask).toInt();
    }
    _view.setUint32(_length, low, Endian.little);
    _view.setUint32(_length + 4, high, Endian.little);
    _length += 8;
  }

  void writeBytes(List<int> bytes) {
    if (bytes.isEmpty) return;
    _ensureCapacity(bytes.length);
    _buffer.setRange(_length, _length + bytes.length, bytes);
    _length += bytes.length;
  }

  /// Writes a PTP length-prefixed UTF-16LE null-terminated string.
  void writePtpString(String value) {
    if (value.isEmpty) {
      writeUint8(0);
      return;
    }
    final units = value.codeUnits;
    if (units.length > 254) {
      throw PtpProtocolException(
        'PTP string exceeds 254 characters (${units.length})',
      );
    }
    writeUint8(units.length + 1);
    for (final unit in units) {
      writeUint16(unit);
    }
    writeUint16(0);
  }

  /// Writes an unprefixed null-terminated UTF-16LE string (used in PTP/IP InitCommandRequest).
  void writeNullTerminatedUtf16(String value) {
    for (final unit in value.codeUnits) {
      writeUint16(unit);
    }
    writeUint16(0);
  }

  void writeUint16Array(List<int> values) {
    writeUint32(values.length);
    for (final v in values) {
      writeUint16(v);
    }
  }

  void writeUint32Array(List<int> values) {
    writeUint32(values.length);
    for (final v in values) {
      writeUint32(v);
    }
  }

  /// Writes UTF-8 bytes of fixed length (padded or truncated if needed).
  void writeFixedAscii(String value, int fixedLength) {
    final encoded = utf8.encode(value);
    _ensureCapacity(fixedLength);
    for (var i = 0; i < fixedLength; i++) {
      _buffer[_length + i] = i < encoded.length ? encoded[i] : 0;
    }
    _length += fixedLength;
  }

  Uint8List toBytes() => Uint8List.fromList(_buffer.sublist(0, _length));
}

/// Bounds-checked little-endian binary reader for PTP and PTP/IP datasets.
class PtpReader {
  PtpReader(Uint8List bytes)
      : _bytes = bytes,
        _view = ByteData.sublistView(bytes);

  final Uint8List _bytes;
  final ByteData _view;
  int _offset = 0;

  int get offset => _offset;
  int get remaining => _bytes.length - _offset;
  bool get isAtEnd => _offset >= _bytes.length;

  void _require(int count) {
    if (_offset + count > _bytes.length) {
      throw PtpProtocolException(
        'Unexpected end of PTP buffer: need $count bytes at offset $_offset, '
        'total=${_bytes.length}',
      );
    }
  }

  int readUint8() {
    _require(1);
    final v = _bytes[_offset];
    _offset += 1;
    return v;
  }

  int readUint16() {
    _require(2);
    final v = _view.getUint16(_offset, Endian.little);
    _offset += 2;
    return v;
  }

  int readInt16() {
    _require(2);
    final v = _view.getInt16(_offset, Endian.little);
    _offset += 2;
    return v;
  }

  int readUint32() {
    _require(4);
    final v = _view.getUint32(_offset, Endian.little);
    _offset += 4;
    return v;
  }

  int readInt32() {
    _require(4);
    final v = _view.getInt32(_offset, Endian.little);
    _offset += 4;
    return v;
  }

  int readUint64() {
    _require(8);
    // Combine two 32-bit little-endian reads: ByteData.getUint64 throws
    // UnsupportedError when compiled with dart2js (Flutter Web).
    final low = _view.getUint32(_offset, Endian.little);
    final high = _view.getUint32(_offset + 4, Endian.little);
    _offset += 8;
    return low + high * PtpWriter._twoPow32;
  }

  Uint8List readBytes(int count) {
    if (count < 0) {
      throw PtpProtocolException('Negative byte count: $count');
    }
    _require(count);
    final slice = Uint8List.fromList(_bytes.sublist(_offset, _offset + count));
    _offset += count;
    return slice;
  }

  Uint8List readRemainingBytes() => readBytes(remaining);

  void skip(int count) {
    if (count < 0) {
      throw PtpProtocolException('Negative skip count: $count');
    }
    _require(count);
    _offset += count;
  }

  /// Reads a PTP length-prefixed UTF-16LE string (first byte is char count including NUL).
  String readPtpString() {
    final numChars = readUint8();
    if (numChars == 0) return '';
    _require(numChars * 2);
    final units = <int>[];
    for (var i = 0; i < numChars; i++) {
      final u = readUint16();
      if (u != 0) units.add(u);
    }
    return String.fromCharCodes(units);
  }

  /// Reads an unprefixed null-terminated UTF-16LE string up to the end of buffer.
  String readNullTerminatedUtf16() {
    final units = <int>[];
    while (remaining >= 2) {
      final u = readUint16();
      if (u == 0) break;
      units.add(u);
    }
    return String.fromCharCodes(units);
  }

  List<int> readUint16Array() {
    final count = readUint32();
    _require(count * 2);
    return List<int>.generate(count, (_) => readUint16());
  }

  List<int> readUint32Array() {
    final count = readUint32();
    _require(count * 4);
    return List<int>.generate(count, (_) => readUint32());
  }
}
