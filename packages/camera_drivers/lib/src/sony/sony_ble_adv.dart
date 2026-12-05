import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';

/// Sony BLE GATT service and characteristic UUIDs for Camera Control and
/// Wi-Fi credential handover (`8000CC00`).
abstract final class SonyBleUuids {
  /// Bluetooth SIG Company Identifier for Sony Corporation.
  static const int companyId = 0x012D;

  /// Sony Camera Control / Wi-Fi handover GATT service (`CC00`).
  static const String cameraControlService =
      '8000cc00-cc00-ffff-ffff-ffffffffffff';

  /// Camera control characteristic (`CC02`).
  static const String cameraControlCharacteristic =
      '8000cc02-cc00-ffff-ffff-ffffffffffff';

  /// Wi-Fi AP SSID characteristic (`CC06`).
  static const String wifiSsidCharacteristic =
      '8000cc06-cc00-ffff-ffff-ffffffffffff';

  /// Wi-Fi AP passphrase characteristic (`CC07`).
  static const String wifiPasswordCharacteristic =
      '8000cc07-cc00-ffff-ffff-ffffffffffff';
}

/// Parsed Sony Camera BLE manufacturer-specific advertising payload (`0x012D`).
///
/// Sony cameras identify themselves with device type prefix `[0x03, 0x00]`.
/// Non-camera Sony `0x012D` devices (such as WH-1000XM headphones or BRAVIA TVs)
/// use different device type headers and are rejected by
/// [tryParseManufacturerData].
class SonyBleAdvInfo {
  SonyBleAdvInfo({
    required Uint8List rawPayload,
    required Map<int, Uint8List> tags,
    this.protocolVersion,
    this.modelCode,
  })  : rawPayload = Uint8List.fromList(rawPayload),
        tags = UnmodifiableMapView<int, Uint8List>(<int, Uint8List>{
          for (final entry in tags.entries)
            entry.key: Uint8List.fromList(entry.value),
        });

  /// Expected device type header bytes for Sony digital cameras (`0x0003` LE).
  static const int cameraDeviceTypeByte0 = 0x03;
  static const int cameraDeviceTypeByte1 = 0x00;
  static const int cameraDeviceType = 0x0003;

  /// TLV tag carrying camera wireless power-on / remote / Wi-Fi handover flags.
  static const int tagFeatureFlags = 0x21;

  /// Tag `0x21` byte-0 feature bitmasks.
  static const int flagWirelessPowerOnEnabled = 0x80;
  static const int flagRemoteControlSupported = 0x40;
  static const int flagWifiHandoverSupported = 0x20;
  static const int flagWifiHandoverEnabled = 0x10;

  /// Raw manufacturer-specific payload bytes (without the 2-byte `0x012D` prefix).
  final Uint8List rawPayload;

  /// Parsed TLV tag map (`tag -> value bytes`).
  final Map<int, Uint8List> tags;

  /// Optional 16-bit little-endian protocol version when present in the
  /// `[0x03, 0x00, verLo, verHi, modelLo, modelHi, ...]` camera header.
  final int? protocolVersion;

  /// Optional 16-bit little-endian camera model code when present in the
  /// 6-byte camera header.
  final int? modelCode;

  /// Always `true` for parsed [SonyBleAdvInfo] instances.
  bool get isCamera => true;

  /// Raw value bytes for Tag `0x21`, or `null` if Tag `0x21` was not present.
  Uint8List? get tag21Bytes => tags[tagFeatureFlags];

  /// Whether Tag `0x21` was present with at least 1 flag byte.
  bool get hasTag21 {
    final value = tag21Bytes;
    return value != null && value.isNotEmpty;
  }

  /// First byte of Tag `0x21`, or `0` if Tag `0x21` is absent/empty.
  int get tag21Flags => hasTag21 ? tag21Bytes![0] : 0;

  /// Bit `0x80`: Camera supports wake-up from powered-off state via BLE.
  bool get wirelessPowerOnEnabled =>
      (tag21Flags & flagWirelessPowerOnEnabled) != 0;

  /// Bit `0x40`: Camera supports BLE remote control.
  bool get remoteControlSupported =>
      (tag21Flags & flagRemoteControlSupported) != 0;

  /// Bit `0x20`: Camera hardware/firmware supports BLE-to-Wi-Fi handover.
  bool get wifiHandoverSupported =>
      (tag21Flags & flagWifiHandoverSupported) != 0;

  /// Bit `0x10`: BLE-to-Wi-Fi handover is currently enabled in camera menu.
  bool get wifiHandoverEnabled =>
      (tag21Flags & flagWifiHandoverEnabled) != 0;

  /// Parses Sony `0x012D` manufacturer-specific advertising bytes.
  ///
  /// Returns `null` if [bytes] does not begin with the Sony Camera device type
  /// header `[0x03, 0x00]` (filtering out non-camera Sony devices like
  /// WH-1000XM headphones and TVs).
  ///
  /// Set [includesCompanyId] to `true` when passing raw CoreBluetooth
  /// `kCBAdvDataManufacturerData` that still includes the leading `0x2D, 0x01`
  /// little-endian company ID.
  static SonyBleAdvInfo? tryParseManufacturerData(
    Uint8List bytes, {
    bool includesCompanyId = false,
  }) {
    var payload = bytes;
    if (includesCompanyId) {
      if (bytes.length < 4 || bytes[0] != 0x2D || bytes[1] != 0x01) {
        return null;
      }
      payload = Uint8List.sublistView(bytes, 2);
    }

    if (payload.length < 2 ||
        payload[0] != cameraDeviceTypeByte0 ||
        payload[1] != cameraDeviceTypeByte1) {
      return null;
    }

    // Real Sony camera packets commonly carry a 4-byte header
    // [verLo, verHi, modelLo, modelHi] after [0x03, 0x00] before TLV tags,
    // while compact frames may place TLVs immediately at offset 2.
    final directTags = _parseTlvTags(payload, 2);
    final headerTags = payload.length >= 6 ? _parseTlvTags(payload, 6) : null;

    final bool useDirectTags = directTags != null &&
        ((directTags[tagFeatureFlags]?.isNotEmpty ?? false) ||
            headerTags == null);

    if (useDirectTags) {
      return SonyBleAdvInfo(
        rawPayload: payload,
        tags: directTags,
      );
    }

    if (headerTags != null) {
      final view = ByteData.sublistView(payload);
      return SonyBleAdvInfo(
        rawPayload: payload,
        tags: headerTags,
        protocolVersion: view.getUint16(2, Endian.little),
        modelCode: view.getUint16(4, Endian.little),
      );
    }

    // Valid [0x03, 0x00] camera header without well-formed TLV tags.
    int? protocolVersion;
    int? modelCode;
    if (payload.length >= 6) {
      final view = ByteData.sublistView(payload);
      protocolVersion = view.getUint16(2, Endian.little);
      modelCode = view.getUint16(4, Endian.little);
    }
    return SonyBleAdvInfo(
      rawPayload: payload,
      tags: const <int, Uint8List>{},
      protocolVersion: protocolVersion,
      modelCode: modelCode,
    );
  }

  static Map<int, Uint8List>? _parseTlvTags(Uint8List bytes, int startOffset) {
    if (startOffset >= bytes.length) {
      return <int, Uint8List>{};
    }
    final parsed = <int, Uint8List>{};
    var pos = startOffset;
    while (pos < bytes.length) {
      if (pos + 2 > bytes.length) {
        return null;
      }
      final tag = bytes[pos];
      final length = bytes[pos + 1];
      if (pos + 2 + length > bytes.length) {
        return null;
      }
      parsed[tag] = Uint8List.fromList(bytes.sublist(pos + 2, pos + 2 + length));
      pos += 2 + length;
    }
    return parsed;
  }

  @override
  String toString() =>
      'SonyBleAdvInfo(hasTag21: $hasTag21, flags: 0x${tag21Flags.toRadixString(16).padLeft(2, '0')}, '
      'wirelessPowerOn: $wirelessPowerOnEnabled, wifiHandoverSupported: $wifiHandoverSupported, '
      'wifiHandoverEnabled: $wifiHandoverEnabled)';
}

/// Decoded Sony camera Wi-Fi AP credentials read from GATT `CC06` & `CC07`.
class SonyWifiCredentials {
  const SonyWifiCredentials({
    required this.ssid,
    required this.passphrase,
  });

  final String ssid;
  final String passphrase;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is SonyWifiCredentials &&
            ssid == other.ssid &&
            passphrase == other.passphrase;
  }

  @override
  int get hashCode => Object.hash(ssid, passphrase);

  @override
  String toString() => 'SonyWifiCredentials(ssid: $ssid)';
}

/// Parser for Sony `8000CC06` (SSID) and `8000CC07` (password) GATT payloads.
abstract final class SonyBleCredentialParser {
  static final RegExp _edgeControlChars = RegExp(r'^[\x00-\x1F\x7F]+|[\x00-\x1F\x7F]+$');

  /// Decodes a single `CC06` or `CC07` credential byte buffer, returning `null`
  /// when [bytes] is `null` or decodes to an empty string.
  static String? decodeField(Uint8List? bytes) {
    if (bytes == null || bytes.isEmpty) {
      return null;
    }
    final nulIndex = bytes.indexOf(0x00);
    final effective = nulIndex >= 0 ? bytes.sublist(0, nulIndex) : bytes;
    if (effective.isEmpty) {
      return null;
    }
    final decoded =
        utf8.decode(effective, allowMalformed: true).replaceAll(_edgeControlChars, '');
    return decoded.isEmpty ? null : decoded;
  }

  /// Parses `CC06` ([ssidBytes]) and `CC07` ([passwordBytes]) into
  /// [SonyWifiCredentials], or returns `null` if either field is missing/empty.
  static SonyWifiCredentials? tryParse({
    Uint8List? ssidBytes,
    Uint8List? passwordBytes,
  }) {
    final ssid = decodeField(ssidBytes);
    final passphrase = decodeField(passwordBytes);
    if (ssid == null || passphrase == null) {
      return null;
    }
    return SonyWifiCredentials(ssid: ssid, passphrase: passphrase);
  }
}
