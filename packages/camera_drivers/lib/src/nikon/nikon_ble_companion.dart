import 'dart:convert';
import 'dart:typed_data';

import 'package:camera_core/camera_core.dart';

/// Nikon SnapBridge BLE GATT definitions and binary payload codecs.
abstract final class NikonBleUuids {
  static const int companyId = 0x0399;

  /// Primary Nikon LSS (Low-energy Smart-device Service) UUID (`0000DE00`).
  static const String smartDeviceService =
      '0000de00-3dd4-4255-8d62-6dc7b9bd5561';

  /// Standard Bluetooth SIG Device Information Service UUID (`0000180A`).
  static const String deviceInformationService =
      '0000180a-0000-1000-8000-00805f9b34fb';

  /// `00002A24` MODEL_NUMBER_STRING (Read, under `0000180A`).
  static const String modelNumberStringCharacteristic =
      '00002a24-0000-1000-8000-00805f9b34fb';

  /// `00002A26` FIRMWARE_REVISION_STRING (Read, under `0000180A`).
  static const String firmwareRevisionStringCharacteristic =
      '00002a26-0000-1000-8000-00805f9b34fb';

  /// `00002000` AUTHENTICATION (Indicate + Write) — 4-stage Blowfish CBC-MAC.
  static const String pairCharacteristic =
      '00002000-3dd4-4255-8d62-6dc7b9bd5561';

  /// `00002001` POWER_CONTROL (Read/Write, 1B enum).
  static const String powerControlCharacteristic =
      '00002001-3dd4-4255-8d62-6dc7b9bd5561';

  /// `00002002` CLIENT_DEVICE_NAME (Write 32B ASCII NUL-padded, post-Stage 4).
  static const String deviceIdCharacteristic =
      '00002002-3dd4-4255-8d62-6dc7b9bd5561';

  /// `00002003` SERVER_DEVICE_NAME (Read camera Classic BT name for BR/EDR).
  static const String serverDeviceNameCharacteristic =
      '00002003-3dd4-4255-8d62-6dc7b9bd5561';

  /// `00002004` CONNECTION_CONFIGURATION (Read encrypted Wi-Fi credentials).
  static const String connectionConfigCharacteristic =
      '00002004-3dd4-4255-8d62-6dc7b9bd5561';

  /// `00002005` CONNECTION_ESTABLISHMENT (Read/Write 1B bitfield:
  /// `[0x01]` start Wi-Fi AP, `[0x02]` start BT SPP, `[0x80]` stop/sleep).
  static const String connectionEstablishmentCharacteristic =
      '00002005-3dd4-4255-8d62-6dc7b9bd5561';

  /// `00002006` CURRENT_TIME (Write 10B; also serves as BLE keepalive).
  static const String timeCharacteristic =
      '00002006-3dd4-4255-8d62-6dc7b9bd5561';

  /// `00002007` LOCATION_INFORMATION (Write GPS fix).
  static const String geoCharacteristic =
      '00002007-3dd4-4255-8d62-6dc7b9bd5561';

  /// `00002008` LSS_CONTROL_POINT (Notify + RW, 2B LE request bitfield).
  static const String lssControlPointCharacteristic =
      '00002008-3dd4-4255-8d62-6dc7b9bd5561';

  /// `00002009` LSS_FEATURE (Read, camera LSS capability flags).
  static const String lssFeatureCharacteristic =
      '00002009-3dd4-4255-8d62-6dc7b9bd5561';

  /// `0000200A` LSS_CONTROL_POINT_2 (Notify + RW).
  static const String lssControlPoint2Characteristic =
      '0000200a-3dd4-4255-8d62-6dc7b9bd5561';

  /// `0000200B` LSS_SERIAL_NUMBER_STRING (Read, camera serial string).
  static const String lssSerialNumberCharacteristic =
      '0000200b-3dd4-4255-8d62-6dc7b9bd5561';

  /// `00002020` LSS status characteristic (Notify).
  static const String lssStatusCharacteristic2020 =
      '00002020-3dd4-4255-8d62-6dc7b9bd5561';

  /// `00002021` LSS status characteristic (Notify).
  static const String lssStatusCharacteristic2021 =
      '00002021-3dd4-4255-8d62-6dc7b9bd5561';

  /// Alias retained for backward compatibility; now points to verified
  /// `00002005` (`CONNECTION_ESTABLISHMENT`).
  static const String experimentalWifiControlCharacteristic =
      connectionEstablishmentCharacteristic;
}

/// Decoded 1-byte enum from Nikon `00002001` (`POWER_CONTROL`) characteristic,
/// matching SnapBridge `BlePowerControlData$Types`.
enum NikonPowerControlState {
  stop(0x00, 'STOP'),
  wakeWait(0x01, 'WAKE_WAIT'),
  invalidWake(0x02, 'INVALID_WAKE'),
  validWake(0x03, 'VALID_WAKE'),
  undefined(-1, 'UNDEFINED');

  const NikonPowerControlState(this.code, this.label);

  final int code;
  final String label;

  static NikonPowerControlState fromByte(int value) {
    return switch (value & 0xFF) {
      0x00 => NikonPowerControlState.stop,
      0x01 => NikonPowerControlState.wakeWait,
      0x02 => NikonPowerControlState.invalidWake,
      0x03 => NikonPowerControlState.validWake,
      _ => NikonPowerControlState.undefined,
    };
  }

  static NikonPowerControlState tryDecode(Uint8List? bytes) {
    if (bytes == null || bytes.isEmpty) {
      return NikonPowerControlState.undefined;
    }
    return fromByte(bytes[0]);
  }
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
    this.satellites = 4,
    this.datum = 'WGS-84',
  });

  final bool validFix;
  final double latitudeDegrees;
  final double longitudeDegrees;
  final double altitudeMeters;
  final DateTime utcTimestamp;
  final int satellites;
  final String datum;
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
  final String direction;
  final String characteristicUuid;
  final Uint8List payload;
  final String note;

  String get hexPayload => NikonBleCodec.formatHex(payload);
}

class NikonBleCompanion implements CameraBleCompanion {
  const NikonBleCompanion();

  @override
  CameraBrand get brand => CameraBrand.nikon;

  @override
  String get serviceUuid => NikonBleUuids.smartDeviceService;

  @override
  String get timeCharacteristicUuid => NikonBleUuids.timeCharacteristic;

  @override
  String get geoCharacteristicUuid => NikonBleUuids.geoCharacteristic;

  @override
  Uint8List encodeTime(
    DateTime localTime, {
    Duration? utcOffset,
    bool dst = false,
  }) =>
      NikonBleCodec.encodeTimePayload(localTime, utcOffset: utcOffset, dst: dst);

  @override
  Uint8List encodeGps({
    required double latitude,
    required double longitude,
    double altitudeMeters = 0.0,
    required DateTime utcTime,
    bool validFix = true,
  }) =>
      NikonBleCodec.encodeGeoPayload(
        latitude: latitude,
        longitude: longitude,
        altitudeMeters: altitudeMeters,
        utcTime: utcTime,
        validFix: validFix,
      );
}

abstract final class NikonBleCodec {
  static Uint8List encodeTimePayload(
    DateTime localTime, {
    Duration? utcOffset,
    bool dst = false,
  }) {
    final offset = utcOffset ?? localTime.timeZoneOffset;
    final utc = DateTime.utc(
      localTime.year,
      localTime.month,
      localTime.day,
      localTime.hour,
      localTime.minute,
      localTime.second,
    ).subtract(offset);
    final totalMinutes = offset.inMinutes.clamp(-720, 840);
    final dstCode = dst ? 0x04 : 0x00;
    final standardMinutes = dst ? (totalMinutes - 60) : totalMinutes;
    final bytes = Uint8List(10);
    final view = ByteData.sublistView(bytes);
    view.setUint16(0, utc.year, Endian.little);
    bytes[2] = utc.month;
    bytes[3] = utc.day;
    bytes[4] = utc.hour;
    bytes[5] = utc.minute;
    bytes[6] = utc.second;
    bytes[7] = dstCode;
    view.setInt8(8, (standardMinutes ~/ 60).clamp(-12, 14));
    bytes[9] = standardMinutes.abs() % 60;
    return bytes;
  }

  static DecodedNikonTime decodeTimePayload(Uint8List bytes) {
    if (bytes.length < 10) {
      throw ArgumentError('Nikon TIME payload requires 10 bytes');
    }
    final view = ByteData.sublistView(bytes);
    final dstOffset = bytes[7];
    final dstMinutes = switch (dstOffset) {
      0x02 => 30,
      0x04 => 60,
      0x08 => 120,
      _ => 0,
    };
    final tzHours = view.getInt8(8);
    final tzMins = bytes[9];
    final standardMinutes =
        tzHours < 0 ? tzHours * 60 - tzMins : tzHours * 60 + tzMins;
    return DecodedNikonTime(
      year: view.getUint16(0, Endian.little),
      month: bytes[2],
      day: bytes[3],
      hour: bytes[4],
      minute: bytes[5],
      second: bytes[6],
      utcOffsetMinutes: standardMinutes + dstMinutes,
      dst: dstOffset != 0,
    );
  }

  /// Encodes the hardware-verified 41-byte Nikon Z-series `00002007` (`GEO`)
  /// payload using integer total-units div/mod so fractional minutes never
  /// round up to `100` (which Nikon firmware silently rejects).
  static Uint8List encodeGeoPayload({
    required double latitude,
    required double longitude,
    double altitudeMeters = 0.0,
    required DateTime utcTime,
    bool validFix = true,
    int satellites = 4,
  }) {
    final utc = utcTime.toUtc();
    final safeLat = latitude.isFinite ? latitude.clamp(-90.0, 90.0) : 0.0;
    final safeLon = longitude.isFinite ? longitude.clamp(-180.0, 180.0) : 0.0;
    final safeAlt = altitudeMeters.isFinite
        ? altitudeMeters.clamp(-65535.0, 65535.0)
        : 0.0;

    // 1 degree = 60 minutes = 600,000 ten-thousandths of a minute.
    final latUnits = (safeLat.abs() * 600000.0).round().clamp(0, 90 * 600000);
    final latDeg = latUnits ~/ 600000;
    final latRem = latUnits % 600000;
    final latMin = latRem ~/ 10000; // strictly 0..59
    final latFrac = latRem % 10000;
    final latSub1 = latFrac ~/ 100; // strictly 0..99
    final latSub2 = latFrac % 100; // strictly 0..99

    final lonUnits = (safeLon.abs() * 600000.0).round().clamp(0, 180 * 600000);
    final lonDeg = lonUnits ~/ 600000;
    final lonRem = lonUnits % 600000;
    final lonMin = lonRem ~/ 10000; // strictly 0..59
    final lonFrac = lonRem % 10000;
    final lonSub1 = lonFrac ~/ 100; // strictly 0..99
    final lonSub2 = lonFrac % 100; // strictly 0..99

    final altRef = safeAlt >= 0 ? 'P' : 'M';
    final absAltMeters = safeAlt.abs().round().clamp(0, 65535);
    final centiseconds = (utc.millisecond ~/ 10).clamp(0, 99);

    final bytes = Uint8List(41);
    final view = ByteData.sublistView(bytes);
    // [0..1] Header flags 0x007F LE (lat/lon/sat/alt/pos/gps/map)
    view.setUint16(0, 0x007F, Endian.little);
    // [2..6] Latitude
    bytes[2] = (safeLat >= 0 ? 'N' : 'S').codeUnitAt(0);
    bytes[3] = latDeg;
    bytes[4] = latMin;
    bytes[5] = latSub1;
    bytes[6] = latSub2;
    // [7..11] Longitude
    bytes[7] = (safeLon >= 0 ? 'E' : 'W').codeUnitAt(0);
    bytes[8] = lonDeg;
    bytes[9] = lonMin;
    bytes[10] = lonSub1;
    bytes[11] = lonSub2;
    // [12] Satellites
    bytes[12] = satellites.clamp(0, 100);
    // [13..15] Altitude ref ('P'/'M') + uint16 LE absolute meters
    bytes[13] = altRef.codeUnitAt(0);
    view.setUint16(14, absAltMeters, Endian.little);
    // [16..22] Embedded 7-byte UTC time
    view.setUint16(16, utc.year, Endian.little);
    bytes[18] = utc.month;
    bytes[19] = utc.day;
    bytes[20] = utc.hour;
    bytes[21] = utc.minute;
    bytes[22] = utc.second;
    // [23] Subseconds (centiseconds 0..99)
    bytes[23] = centiseconds;
    // [24] Valid flag (0x01 = valid fix, 0x00 = invalid)
    bytes[24] = validFix ? 0x01 : 0x00;
    // [25..30] ASCII "WGS-84"
    const datumAscii = [0x57, 0x47, 0x53, 0x2D, 0x38, 0x34];
    for (var i = 0; i < datumAscii.length; i++) {
      bytes[25 + i] = datumAscii[i];
    }
    // [31..40] 10 bytes zero padding (already zeroed)
    return bytes;
  }

  static DecodedNikonGeo decodeGeoPayload(Uint8List bytes) {
    if (bytes.length < 41) {
      throw ArgumentError('Nikon GEO payload requires 41 bytes');
    }
    final view = ByteData.sublistView(bytes);
    final latSign = bytes[2] == 'S'.codeUnitAt(0) ? -1.0 : 1.0;
    final latDeg = bytes[3];
    final latMin = bytes[4] + (bytes[5] * 100 + bytes[6]) / 10000.0;
    final lat = latSign * (latDeg + latMin / 60.0);

    final lonSign = bytes[7] == 'W'.codeUnitAt(0) ? -1.0 : 1.0;
    final lonDeg = bytes[8];
    final lonMin = bytes[9] + (bytes[10] * 100 + bytes[11]) / 10000.0;
    final lon = lonSign * (lonDeg + lonMin / 60.0);

    final satellites = bytes[12];
    final altSign = bytes[13] == 'M'.codeUnitAt(0) ? -1.0 : 1.0;
    final altMeters = altSign * view.getUint16(14, Endian.little).toDouble();

    final utc = DateTime.utc(
      view.getUint16(16, Endian.little),
      bytes[18],
      bytes[19],
      bytes[20],
      bytes[21],
      bytes[22],
      bytes[23] * 10,
    );
    final valid = bytes[24] == 0x01;
    final datum = ascii.decode(bytes.sublist(25, 31), allowInvalid: true);

    return DecodedNikonGeo(
      validFix: valid,
      latitudeDegrees: lat,
      longitudeDegrees: lon,
      altitudeMeters: altMeters,
      utcTimestamp: utc,
      satellites: satellites,
      datum: datum,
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

  /// Encodes a controller device name as a 32-byte ASCII NUL-padded buffer
  /// for `00002002` (`CLIENT_DEVICE_NAME`) written immediately after Stage 4.
  ///
  /// Non-printable or non-ASCII code units are replaced with `_`, and names
  /// longer than 32 bytes are truncated to 32 bytes.
  static Uint8List buildClientDeviceName32(String name) {
    final out = Uint8List(32);
    var written = 0;
    for (final rune in name.runes) {
      if (written >= 32) break;
      final byte = (rune >= 0x20 && rune <= 0x7E) ? rune : 0x5F; // '_'
      out[written++] = byte;
    }
    return out;
  }

  static String formatHex(Uint8List bytes) {
    if (bytes.isEmpty) return '<empty>';
    return bytes
        .map((b) => b.toRadixString(16).padLeft(2, '0').toUpperCase())
        .join(' ');
  }
}
