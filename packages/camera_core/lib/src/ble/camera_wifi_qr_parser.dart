import '../camera_contract.dart';
import 'power_off_wakeup.dart';

/// Parsed camera Wi-Fi hotspot credentials extracted from a camera QR code
/// or manual credential string.
class CameraWifiCredentials {
  const CameraWifiCredentials({
    required this.ssid,
    required this.passphrase,
    this.brandHint,
    this.hostHint,
    required this.rawPayload,
  });

  final String ssid;
  final String passphrase;
  final CameraBrand? brandHint;
  final String? hostHint;
  final String rawPayload;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CameraWifiCredentials &&
            ssid == other.ssid &&
            passphrase == other.passphrase &&
            brandHint == other.brandHint &&
            hostHint == other.hostHint &&
            rawPayload == other.rawPayload;
  }

  @override
  int get hashCode =>
      Object.hash(ssid, passphrase, brandHint, hostHint, rawPayload);

  @override
  String toString() =>
      'CameraWifiCredentials(ssid: $ssid, brandHint: $brandHint, hostHint: $hostHint)';
}

/// Parses camera Wi-Fi QR payloads across standard `WIFI:` codes, Sony
/// `W01:` proprietary QR codes, and plain `SSID`/`PASS` fallbacks.
abstract final class CameraWifiQrParser {
  /// Parses [raw] into [CameraWifiCredentials], or returns `null` if invalid.
  ///
  /// Supported formats:
  /// 1. Standard Wi-Fi QR: `WIFI:S:<ssid>;T:<type>;P:<pass>;;` (any field order,
  ///    handling escaped `\;`, `\:`, `\,`, `\\`, `\"`).
  /// 2. Sony camera QR: `W01:S:<ssid_or_suffix>;P:<pass>;C:<model>;M:<mac>;`
  ///    or standard `WIFI:S:DIRECT-...`.
  /// 3. Key-value fallback (`SSID=...;PASS=...`) and plain 2-line
  ///    `SSID\nPassword` fallback.
  static CameraWifiCredentials? parse(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return null;
    }

    final upper = trimmed.toUpperCase();
    if (upper.startsWith('WIFI:')) {
      final standard = _parseStandardWifiQr(trimmed, raw);
      if (standard != null) {
        return standard;
      }
      if (_looksLikeStandardWifiQr(trimmed)) {
        return null;
      }
    }
    if (upper.startsWith('W01:')) {
      return _parseSonyW01Qr(trimmed, raw);
    }

    final kv = _parseKeyValueFallback(trimmed, raw);
    if (kv != null) {
      return kv;
    }

    return _parseTwoLineFallback(trimmed, raw);
  }

  static bool _looksLikeStandardWifiQr(String trimmed) {
    final body = trimmed.substring(5);
    return RegExp(r'^[STPHstph]:').hasMatch(body);
  }

  /// Infers a [CameraBrand] by case-insensitively matching [ssid] against
  /// [PowerOffWakeupCatalog] SSID prefixes.
  static CameraBrand? inferBrandFromSsid(String ssid) {
    final normalized = ssid.trim().toLowerCase();
    if (normalized.isEmpty) {
      return null;
    }
    for (final profile in PowerOffWakeupCatalog.all) {
      for (final prefix in profile.wifiSsidPrefixes) {
        if (prefix.isNotEmpty && normalized.startsWith(prefix.toLowerCase())) {
          return profile.brand;
        }
      }
    }
    return null;
  }

  static CameraWifiCredentials? _parseStandardWifiQr(
    String trimmed,
    String rawPayload,
  ) {
    final body = trimmed.substring(5);
    final fields = _parseEscapedFields(body);
    final ssid = fields['S'];
    if (ssid == null || ssid.isEmpty) {
      return null;
    }
    final passphrase = fields['P'] ?? '';
    final brandHint = inferBrandFromSsid(ssid);
    final hostHint = brandHint != null
        ? PowerOffWakeupCatalog.forBrand(brandHint).defaultGatewayHost
        : null;

    return CameraWifiCredentials(
      ssid: ssid,
      passphrase: passphrase,
      brandHint: brandHint,
      hostHint: hostHint,
      rawPayload: rawPayload,
    );
  }

  static CameraWifiCredentials? _parseSonyW01Qr(
    String trimmed,
    String rawPayload,
  ) {
    final body = trimmed.substring(4);
    final fields = _parseEscapedFields(body);
    final rawSsid = fields['S'];
    if (rawSsid == null || rawSsid.isEmpty) {
      return null;
    }
    final model = fields['C']?.trim();
    final ssid = _composeSonySsid(rawSsid, model);
    final passphrase = fields['P'] ?? '';

    return CameraWifiCredentials(
      ssid: ssid,
      passphrase: passphrase,
      brandHint: CameraBrand.sony,
      hostHint: PowerOffWakeupCatalog.sony.defaultGatewayHost,
      rawPayload: rawPayload,
    );
  }

  static String _composeSonySsid(String rawSsid, String? model) {
    if (rawSsid.toUpperCase().startsWith('DIRECT-')) {
      return rawSsid;
    }
    if (model != null && model.isNotEmpty) {
      return 'DIRECT-$rawSsid:$model';
    }
    return rawSsid;
  }

  static Map<String, String> _parseEscapedFields(String body) {
    final result = <String, String>{};
    final current = StringBuffer();
    var escaped = false;

    void flushSegment(String segment) {
      if (segment.isEmpty) return;
      final colonIdx = _findFirstUnescapedColon(segment);
      if (colonIdx <= 0) return;
      final key = segment.substring(0, colonIdx).trim().toUpperCase();
      final rawValue = segment.substring(colonIdx + 1);
      if (key.isEmpty) return;
      result[key] = _unescapeWifiValue(rawValue);
    }

    for (var i = 0; i < body.length; i++) {
      final ch = body[i];
      if (escaped) {
        current.write(r'\');
        current.write(ch);
        escaped = false;
        continue;
      }
      if (ch == r'\') {
        escaped = true;
        continue;
      }
      if (ch == ';') {
        flushSegment(current.toString());
        current.clear();
        continue;
      }
      current.write(ch);
    }
    if (escaped) {
      current.write(r'\');
    }
    flushSegment(current.toString());
    return result;
  }

  static int _findFirstUnescapedColon(String segment) {
    var escaped = false;
    for (var i = 0; i < segment.length; i++) {
      final ch = segment[i];
      if (escaped) {
        escaped = false;
        continue;
      }
      if (ch == r'\') {
        escaped = true;
        continue;
      }
      if (ch == ':') {
        return i;
      }
    }
    return -1;
  }

  static String _unescapeWifiValue(String rawValue) {
    final out = StringBuffer();
    var escaped = false;
    for (var i = 0; i < rawValue.length; i++) {
      final ch = rawValue[i];
      if (escaped) {
        out.write(ch);
        escaped = false;
        continue;
      }
      if (ch == r'\') {
        escaped = true;
        continue;
      }
      out.write(ch);
    }
    if (escaped) {
      out.write(r'\');
    }
    return out.toString();
  }

  static final RegExp _kvSemicolonSplit = RegExp(
    r';(?=\s*(?:SSID|NETWORK|WI-FI|WIFI|PASS|PASSWORD|PWD|PSK|PASSPHRASE|KEY|密码|HOST|IP|GATEWAY)\s*[=:：])',
    caseSensitive: false,
  );

  static int _findFirstKeyValueSeparator(String segment) {
    var best = -1;
    for (final sep in const ['=', ':', '：']) {
      final idx = segment.indexOf(sep);
      if (idx > 0 && (best < 0 || idx < best)) {
        best = idx;
      }
    }
    return best;
  }

  static CameraWifiCredentials? _parseKeyValueFallback(
    String trimmed,
    String rawPayload,
  ) {
    final lines = trimmed
        .split(RegExp(r'\r?\n'))
        .where((line) => line.trim().isNotEmpty);
    final segments = <String>[];
    for (final line in lines) {
      for (final part in line.split(_kvSemicolonSplit)) {
        if (part.trim().isNotEmpty) {
          segments.add(part);
        }
      }
    }
    if (segments.isEmpty) {
      return null;
    }

    String? ssid;
    String? passphrase;
    String? explicitHost;
    var matchedKeyCount = 0;

    for (final seg in segments) {
      final sepIdx = _findFirstKeyValueSeparator(seg);
      if (sepIdx <= 0) {
        continue;
      }
      final key = seg.substring(0, sepIdx).trim().toUpperCase();
      final rawValue = seg.substring(sepIdx + 1);

      switch (key) {
        case 'SSID' || 'NETWORK' || 'WI-FI' || 'WIFI':
          final value = rawValue.trim();
          if (value.isNotEmpty) {
            ssid = value;
            matchedKeyCount++;
          }
        case 'PASS' || 'PASSWORD' || 'PWD' || 'PSK' || 'PASSPHRASE' || 'KEY' || '密码':
          if (rawValue.trim().isEmpty) {
            passphrase = '';
          } else {
            passphrase = rawValue.startsWith(' ')
                ? rawValue.substring(1)
                : rawValue;
          }
          matchedKeyCount++;
        case 'HOST' || 'IP' || 'GATEWAY':
          final value = rawValue.trim();
          if (value.isNotEmpty) {
            explicitHost = value;
          }
      }
    }

    if (ssid == null || ssid.isEmpty || matchedKeyCount == 0) {
      return null;
    }

    final brandHint = inferBrandFromSsid(ssid);
    final hostHint = explicitHost ??
        (brandHint != null
            ? PowerOffWakeupCatalog.forBrand(brandHint).defaultGatewayHost
            : null);

    return CameraWifiCredentials(
      ssid: ssid,
      passphrase: passphrase ?? '',
      brandHint: brandHint,
      hostHint: hostHint,
      rawPayload: rawPayload,
    );
  }

  static CameraWifiCredentials? _parseTwoLineFallback(
    String trimmed,
    String rawPayload,
  ) {
    final lines = trimmed
        .split(RegExp(r'\r?\n'))
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList();
    if (lines.length != 2) {
      return null;
    }

    final ssid = lines[0];
    final passphrase = lines[1];
    if (ssid.isEmpty ||
        ssid.length > 64 ||
        ssid.contains('://') ||
        passphrase.contains('://')) {
      return null;
    }

    final brandHint = inferBrandFromSsid(ssid);
    final hostHint = brandHint != null
        ? PowerOffWakeupCatalog.forBrand(brandHint).defaultGatewayHost
        : null;

    return CameraWifiCredentials(
      ssid: ssid,
      passphrase: passphrase,
      brandHint: brandHint,
      hostHint: hostHint,
      rawPayload: rawPayload,
    );
  }
}
