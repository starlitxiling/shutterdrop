import 'dart:convert';
import 'dart:typed_data';

/// Nikon SnapBridge BLE GATT definitions and binary payload codecs.
///
/// Based on community reverse-engineering (`gkoh/furble`, `hurui200320/nsg`,
/// and Nikon Smart Device service `0000de00-3dd4-4255-8d62-6dc7b9bd5561`).
abstract final class NikonBleUuids {
  /// Nikon Bluetooth SIG Company Identifier (0x0399).
  static const int companyId = 0x0399;

  static const String smartDeviceService =
      '0000de00-3dd4-4255-8d62-6dc7b9bd5561';

  /// Pairing / challenge handshake characteristic (0x2000).
  static const String pairCharacteristic =
      '00002000-3dd4-4255-8d62-6dc7b9bd5561';

  /// Client Device ID / name characteristic (0x2002).
  static const String deviceIdCharacteristic =
      '00002002-3dd4-4255-8d62-6dc7b9bd5561';

  /// Camera clock / timezone synchronization characteristic (0x2006).
  static const String timeCharacteristic =
      '00002006-3dd4-4255-8d62-6dc7b9bd5561';

  /// Camera GPS / geolocation injection characteristic (0x2007).
  static const String geoCharacteristic =
      '00002007-3dd4-4255-8d62-6dc7b9bd5561';

  /// Experimental Wi-Fi wakeup trigger placeholder: firmware-dependent across
  /// early Z bodies (Z5/Z6/Z7); verify via GATT Inspector before relying on it.
  static const String experimentalWifiControlCharacteristic =
      '00002003-3dd4-4255-8d62-6dc7b9bd5561';
}

class DecodedNikonTime {
  const DecodedNikonTime({
    required this.year,
    required this.month,
    required this.day,
    required this.hour,
    required this.minute,
    required this.second,
    required this.utcOffsetMinutes,
    required this.dst,
  });

  final int year;
  final int month;
  final int day;
  final int hour;
  final int minute;
  final int second;
  final int utcOffsetMinutes;
  final bool dst;
}

class DecodedNikonGeo {
  const DecodedNikonGeo({
    required this.validFix,
    required this.latitudeDegrees,
    required this.longitudeDegrees,
    required this.altitudeMeters,
    required this.utcTimestamp,
  });

  final bool validFix;
  final double latitudeDegrees;
  final double longitudeDegrees;
  final double altitudeMeters;
  final DateTime utcTimestamp;
}

class GattLogEntry {
  const GattLogEntry({
    required this.timestamp,
    required this.direction,
    required this.characteristicUuid,
    required this.payload,
    required this.note,
  });

  final DateTime timestamp;
  final String direction; // 'TX', 'RX', 'INFO', 'WARN'
  final String characteristicUuid;
  final Uint8List payload;
  final String note;

  String get hexPayload => NikonBleCodec.formatHex(payload);
}

abstract final class NikonBleCodec {
  /// Encodes local time + UTC offset for Nikon BLE TIME characteristic (`0x2006`).
  ///
  /// Layout (10 bytes, Little-Endian):
  /// - [0..1] uint16 year
  /// - [2] uint8 month (1..12)
  /// - [3] uint8 day (1..31)
  /// - [4] uint8 hour (0..23)
  /// - [5] uint8 minute (0..59)
  /// - [6] uint8 second (0..59)
  /// - [7] int8 utcOffsetQuarterHours (e.g., +8h => +32)
  /// - [8] uint8 dstFlag (0 or 1)
  /// - [9] uint8 reserved (0)
  static Uint8List encodeTimePayload(
    DateTime localTime, {
    Duration? utcOffset,
    bool dst = false,
  }) {
    final offset = utcOffset ?? localTime.timeZoneOffset;
    final quarterHours = (offset.inMinutes / 15).round().clamp(-48, 56);
    final bytes = Uint8List(10);
    final view = ByteData.sublistView(bytes);
    view.setUint16(0, localTime.year, Endian.little);
    bytes[2] = localTime.month;
    bytes[3] = localTime.day;
    bytes[4] = localTime.hour;
    bytes[5] = localTime.minute;
    bytes[6] = localTime.second;
    view.setInt8(7, quarterHours);
    bytes[8] = dst ? 1 : 0;
    bytes[9] = 0;
    return bytes;
  }

  static DecodedNikonTime decodeTimePayload(Uint8List bytes) {
    if (bytes.length < 10) {
      throw ArgumentError('Nikon TIME payload requires 10 bytes');
    }
    final view = ByteData.sublistView(bytes);
    return DecodedNikonTime(
      year: view.getUint16(0, Endian.little),
      month: bytes[2],
      day: bytes[3],
      hour: bytes[4],
      minute: bytes[5],
      second: bytes[6],
      utcOffsetMinutes: view.getInt8(7) * 15,
      dst: bytes[8] != 0,
    );
  }

  /// Encodes GPS position in Degrees + Decimal Minutes (`DD° MM.mmmm'`)
  /// matching Nikon Z5 `0x2007` GEO payload format (26 bytes, Little-Endian).
  ///
  /// Layout:
  /// - [0] uint8 flags (bit 0 = valid fix)
  /// - [1] uint8 latitude hemisphere ('N' or 'S')
  /// - [2] uint8 latitude degrees (0..90)
  /// - [3] uint8 latitude whole minutes (0..59)
  /// - [4..5] uint16 latitude fractional minutes * 10000 (0..9999)
  /// - [6] uint8 longitude hemisphere ('E' or 'W')
  /// - [7] uint8 longitude degrees (0..180)
  /// - [8] uint8 longitude whole minutes (0..59)
  /// - [9..10] uint16 longitude fractional minutes * 10000 (0..9999)
  /// - [11..14] int32 altitude in decimeters (altitudeMeters * 10)
  /// - [15..16] uint16 UTC year
  /// - [17] uint8 UTC month
  /// - [18] uint8 UTC day
  /// - [19] uint8 UTC hour
  /// - [20] uint8 UTC minute
  /// - [21] uint8 UTC second
  /// - [22..25] uint32 datum ('WGS84' tag / reserved = 0x0001)
  static Uint8List encodeGeoPayload({
    required double latitude,
    required double longitude,
    double altitudeMeters = 0.0,
    required DateTime utcTime,
    bool validFix = true,
  }) {
    final utc = utcTime.toUtc();
    final latAbs = latitude.abs();
    final latDeg = latAbs.floor().clamp(0, 90);
    final latMinTotal = (latAbs - latDeg) * 60.0;
    final latMin = latMinTotal.floor().clamp(0, 59);
    final latMinFrac = ((latMinTotal - latMin) * 10000).round().clamp(0, 9999);

    final lonAbs = longitude.abs();
    final lonDeg = lonAbs.floor().clamp(0, 180);
    final lonMinTotal = (lonAbs - lonDeg) * 60.0;
    final lonMin = lonMinTotal.floor().clamp(0, 59);
    final lonMinFrac = ((lonMinTotal - lonMin) * 10000).round().clamp(0, 9999);

    final altDecimeters = (altitudeMeters * 10).round();

    final bytes = Uint8List(26);
    final view = ByteData.sublistView(bytes);
    bytes[0] = validFix ? 0x01 : 0x00;
    bytes[1] = (latitude >= 0 ? 'N' : 'S').codeUnitAt(0);
    bytes[2] = latDeg;
    bytes[3] = latMin;
    view.setUint16(4, latMinFrac, Endian.little);
    bytes[6] = (longitude >= 0 ? 'E' : 'W').codeUnitAt(0);
    bytes[7] = lonDeg;
    bytes[8] = lonMin;
    view.setUint16(9, lonMinFrac, Endian.little);
    view.setInt32(11, altDecimeters, Endian.little);
    view.setUint16(15, utc.year, Endian.little);
    bytes[17] = utc.month;
    bytes[18] = utc.day;
    bytes[19] = utc.hour;
    bytes[20] = utc.minute;
    bytes[21] = utc.second;
    view.setUint32(22, 0x00000001, Endian.little);
    return bytes;
  }

  static DecodedNikonGeo decodeGeoPayload(Uint8List bytes) {
    if (bytes.length < 26) {
      throw ArgumentError('Nikon GEO payload requires 26 bytes');
    }
    final view = ByteData.sublistView(bytes);
    final valid = (bytes[0] & 0x01) != 0;

    final latSign = bytes[1] == 'S'.codeUnitAt(0) ? -1.0 : 1.0;
    final latDeg = bytes[2];
    final latMin = bytes[3] + view.getUint16(4, Endian.little) / 10000.0;
    final lat = latSign * (latDeg + latMin / 60.0);

    final lonSign = bytes[6] == 'W'.codeUnitAt(0) ? -1.0 : 1.0;
    final lonDeg = bytes[7];
    final lonMin = bytes[8] + view.getUint16(9, Endian.little) / 10000.0;
    final lon = lonSign * (lonDeg + lonMin / 60.0);

    final altMeters = view.getInt32(11, Endian.little) / 10.0;
    final utc = DateTime.utc(
      view.getUint16(15, Endian.little),
      bytes[17],
      bytes[18],
      bytes[19],
      bytes[20],
      bytes[21],
    );

    return DecodedNikonGeo(
      validFix: valid,
      latitudeDegrees: lat,
      longitudeDegrees: lon,
      altitudeMeters: altMeters,
      utcTimestamp: utc,
    );
  }

  static String formatDmsPair(double latitude, double longitude) {
    String fmt(double value, String pos, String neg) {
      final hemi = value >= 0 ? pos : neg;
      final abs = value.abs();
      final deg = abs.floor();
      final min = (abs - deg) * 60.0;
      return "$deg° ${min.toStringAsFixed(4)}' $hemi";
    }

    return '${fmt(latitude, 'N', 'S')}, ${fmt(longitude, 'E', 'W')}';
  }

  static Uint8List buildDeviceNamePayload(String name) {
    final sanitized = name.length > 20 ? name.substring(0, 20) : name;
    return Uint8List.fromList(utf8.encode(sanitized));
  }

  static String formatHex(Uint8List bytes) {
    if (bytes.isEmpty) return '<empty>';
    return bytes
        .map((b) => b.toRadixString(16).padLeft(2, '0').toUpperCase())
        .join(' ');
  }
}
