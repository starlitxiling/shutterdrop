import 'dart:convert';

import 'package:camera_drivers/camera_drivers.dart';
import 'package:flutter/services.dart';
import 'package:shutterdrop_native/shutterdrop_native.dart';

import '../config/app_build_config.dart';
import 'ble_gps_controller.dart';
import 'camera_session_controller.dart';
import 'platform_bridge.dart';

/// Builds and exports strictly sanitized connection diagnostic reports for
/// troubleshooting OEM BLE/Wi-Fi/USB quirks without leaking user PII.
///
/// Privacy redlines (Carbon P0-PRIVACY-1):
/// 1. GATT hex payloads use an explicit UUID WHITELIST (`2001`, `2005`, `2008`,
///    `2009` 1–4B status/control flags ONLY). All other characteristics—including
///    `2007` (exact GPS coordinates), `2004`/`CC06`/`CC07`/`20004` (Wi-Fi
///    credentials), `200B` (serial number), `2000`/`2002` (auth/device name)—
///    emit `<redacted len=NB>`.
/// 2. Device hardware reports `Build.MANUFACTURER` + `Build.MODEL` only (never
///    `Settings.Global.DEVICE_NAME`).
/// 3. Masks SSIDs, BSSIDs/MAC addresses, camera serials (last 3 chars only),
///    exact coordinates, URLs/tokens, and omits photographer cards & passphrases.
abstract final class DiagnosticLogExporter {
  static const int maxReportBytes = 64 * 1024;
  static const int maxGattLogLines = 80;
  static const int maxTaskErrorLines = 20;

  /// Only small 1–4B control/status characteristics may emit hex bytes.
  static const Set<String> _hexAllowedShortUuids = <String>{
    '00002001',
    '00002005',
    '00002008',
    '00002009',
  };

  static bool isGattHexAllowed(String characteristicUuid) {
    final normalized = characteristicUuid.trim().toLowerCase();
    for (final prefix in _hexAllowedShortUuids) {
      if (normalized == prefix || normalized.startsWith('$prefix-')) {
        return true;
      }
    }
    return false;
  }

  static String formatSanitizedGattPayload(
    String characteristicUuid,
    Uint8List payload,
  ) {
    if (payload.isEmpty) return '<empty>';
    if (isGattHexAllowed(characteristicUuid) && payload.length <= 4) {
      return NikonBleCodec.formatHex(payload);
    }
    return '<redacted len=${payload.length}B>';
  }

  static String maskSsid(String? ssid) {
    final clean = ssid?.trim() ?? '';
    if (clean.isEmpty) return '<none>';
    if (clean.length <= 4) return '****';
    final prefixLen = clean.length >= 8 ? 4 : 2;
    final suffixLen = 2;
    return '${clean.substring(0, prefixLen)}****${clean.substring(clean.length - suffixLen)}';
  }

  static String maskMacOrBssid(String? value) {
    final clean = value?.trim() ?? '';
    if (clean.isEmpty) return '<none>';
    final parts = clean.split(':');
    if (parts.length == 6) {
      return '${parts.first}:**:**:**:**:${parts.last}';
    }
    if (clean.length <= 4) return '****';
    return '${clean.substring(0, 2)}****${clean.substring(clean.length - 2)}';
  }

  static String maskSerial(String? serial) {
    final clean = serial?.trim() ?? '';
    if (clean.isEmpty) return '<none>';
    if (clean.length <= 3) return '***';
    return '${'*' * (clean.length - 3)}${clean.substring(clean.length - 3)}';
  }

  static final RegExp _macPattern = RegExp(
    r'\b([0-9A-Fa-f]{2})(?::[0-9A-Fa-f]{2}){4}:([0-9A-Fa-f]{2})\b',
  );
  static final RegExp _uuid36Pattern = RegExp(
    r'\b[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}\b',
  );
  static final RegExp _serialKvPattern = RegExp(
    r'(serial|cameraSerial)\s*[:=]\s*([^\s,;)]+)',
    caseSensitive: false,
  );
  static final RegExp _secretKvPattern = RegExp(
    r'(passphrase|password|pwd|token|secret|ssid|classicName|00002003)\s*[:=]\s*[^,;)\r\n]+',
    caseSensitive: false,
  );
  static final RegExp _quotedHotspotPattern = RegExp(
    r'(热点|Wi-Fi\s*|设备\s*|切换至|记住|旧的?)\s*[「"]([^」"]+)[」"]',
    caseSensitive: false,
  );
  static final RegExp _quotedCornerBracketPattern = RegExp(
    r'「([^」]+)」',
  );
  static final RegExp _hasAsciiAlnumPattern = RegExp(r'[A-Za-z0-9]');
  static const Set<String> _benignQuotedLabels = <String>{
    '确定 (OK)',
    '连接至智能设备 / Wi-Fi 连接',
  };
  static final RegExp _targetDevicePhrasePattern = RegExp(
    r'\b((?:bond(?:\s+already\s+present|\s+failed/rejected)?|pairing\s+error|discovery|createBond\(\)\s+returned\s+false|wake\s+pulse\s+(?:completed|failed))\s+for|Classic\s+BT\s+found(?:\s+already-bonded)?|LE-only\s+candidate|paired\s+with)\s+([^:;(\r\n,]+)',
    caseSensitive: false,
  );
  static final RegExp _cameraBroadcastSerialPattern = RegExp(
    r'\b(?:Z[_ ]?[0-9A-Za-z]{1,8}[_ -]\d{4,}[0-9A-Za-z_-]*|(?:NIKON|EOS|ILCE|DIRECT)(?:[_ :-][0-9A-Za-z_ :-]{0,20})?\d{4,}[0-9A-Za-z_-]*)\b',
    caseSensitive: false,
  );
  static final RegExp _parenSerialPattern = RegExp(
    r'\(([0-9A-Za-z_-]{5,})\)',
  );
  static final RegExp _dmsCoordPattern = RegExp(
    r"\d{1,3}°\s*\d{1,2}\.\d+'\s*[NSEW]",
  );
  static final RegExp _latLonKvPattern = RegExp(
    r'(lat|lon|lng|latitude|longitude)\s*[:=]\s*-?\d+(?:\.\d+)?',
    caseSensitive: false,
  );
  static final RegExp _urlPattern = RegExp(r'https?://[^\s)]+');

  static const Set<String> _benignForTargets = <String>{
    'ble reconnect',
    'ble',
    'wi-fi',
    'wifi',
    'timeout',
    'retry',
    'reconnect',
    'classic bt',
  };

  static String _maskTargetPhraseSegment(String rawSegment) {
    final trimmed = rawSegment.trim();
    if (trimmed.isEmpty) return rawSegment;
    if (trimmed.contains('****') ||
        trimmed.contains(':**:') ||
        trimmed.contains('<redacted')) {
      return rawSegment;
    }
    final lower = trimmed.toLowerCase();
    if (_benignForTargets.contains(lower) ||
        lower.startsWith('ble reconnect')) {
      return rawSegment;
    }
    final leading = rawSegment.substring(0, rawSegment.indexOf(trimmed));
    final trailing =
        rawSegment.substring(rawSegment.indexOf(trimmed) + trimmed.length);
    return '$leading${maskSsid(trimmed)}$trailing';
  }

  static String redactFreeText(String raw) {
    var out = raw;
    out = out.replaceAllMapped(
      _macPattern,
      (m) => '${m.group(1)}:**:**:**:**:${m.group(2)}',
    );
    out = out.replaceAllMapped(_uuid36Pattern, (m) {
      final token = m.group(0)!;
      // Preserve standard Bluetooth SIG 16-bit base UUIDs (e.g. 00002000-0000-1000-8000-00805f9b34fb).
      if (token.toLowerCase().endsWith('-0000-1000-8000-00805f9b34fb')) {
        return token;
      }
      return '<redacted-uuid>';
    });
    out = out.replaceAllMapped(
      _serialKvPattern,
      (m) => '${m.group(1)}=${maskSerial(m.group(2))}',
    );
    out = out.replaceAllMapped(
      _secretKvPattern,
      (m) => '${m.group(1)}=<redacted>',
    );
    out = out.replaceAllMapped(
      _quotedHotspotPattern,
      (m) => '${m.group(1)}「${maskSsid(m.group(2))}」',
    );
    out = out.replaceAllMapped(_quotedCornerBracketPattern, (m) {
      final inner = m.group(1) ?? '';
      if (inner.contains('****') ||
          inner.contains('<redacted') ||
          inner.contains('→') ||
          inner.contains('ShutterDrop') ||
          _benignQuotedLabels.contains(inner) ||
          !_hasAsciiAlnumPattern.hasMatch(inner)) {
        return m.group(0)!;
      }
      return '「${maskSsid(inner)}」';
    });
    out = out.replaceAllMapped(_targetDevicePhrasePattern, (m) {
      final prefix = m.group(1)!;
      final target = m.group(2)!;
      if (target.contains(' / ')) {
        final maskedParts =
            target.split(' / ').map(_maskTargetPhraseSegment).join(' / ');
        return '$prefix $maskedParts';
      }
      return '$prefix ${_maskTargetPhraseSegment(target)}';
    });
    out = out.replaceAllMapped(
      _cameraBroadcastSerialPattern,
      (m) => maskSsid(m.group(0)),
    );
    out = out.replaceAll(_dmsCoordPattern, '<redacted-coord>');
    out = out.replaceAllMapped(
      _latLonKvPattern,
      (m) => '${m.group(1)}=<redacted>',
    );
    out = out.replaceAll(_urlPattern, '<redacted-url>');
    return out;
  }

  static String _redactCameraModel(String rawModel) {
    final base = redactFreeText(rawModel);
    return base.replaceAllMapped(_parenSerialPattern, (m) {
      final token = m.group(1) ?? '';
      // Mask parenthesized serial-like identifiers (5+ chars containing digits).
      if (RegExp(r'\d').hasMatch(token)) {
        return '(${maskSerial(token)})';
      }
      return m.group(0)!;
    });
  }

  static String buildSanitizedReport({
    required CameraSessionController cameraController,
    required BleGpsController bleController,
    Map<String, Object?>? platformInfo,
    DateTime? generatedAt,
  }) {
    final now = (generatedAt ?? DateTime.now()).toUtc();
    final info = platformInfo ?? cameraController.devicePlatformInfo;
    final buf = StringBuffer();

    buf.writeln('=== ShutterDrop Connection Diagnostic Report ===');
    buf.writeln('generatedAtUtc: ${now.toIso8601String()}');
    buf.writeln('appVersion: ${AppBuildConfig.appVersion}');
    buf.writeln(
      'device: ${info['os'] ?? 'unknown'} ${info['release'] ?? ''} '
      '(sdk=${info['sdkInt'] ?? '?'}) · '
      '${info['manufacturer'] ?? 'unknown'} ${info['model'] ?? 'unknown'}',
    );
    buf.writeln();

    buf.writeln('--- Active Session ---');
    buf.writeln('connected: ${cameraController.isConnected}');
    buf.writeln('brand: ${cameraController.activeBrand.name}');
    buf.writeln('cameraModel: ${_redactCameraModel(cameraController.cameraModel)}');
    buf.writeln(
      'connectionKind: ${cameraController.connectionKind?.name ?? 'none'}',
    );
    buf.writeln('powerOffWakeup: ${cameraController.isPowerOffSession}');
    buf.writeln('vpnHijackDetected: ${cameraController.vpnHijackDetected}');
    buf.writeln('importMode: ${cameraController.importQualityMode.name}');
    buf.writeln(
      'wifiLink: freqMhz=${cameraController.connectedWifiFrequencyMhz ?? 'n/a'} '
      'linkMbps=${cameraController.connectedWifiLinkSpeedMbps ?? 'n/a'}',
    );
    if (cameraController.statusError != null) {
      buf.writeln(
        'statusError: ${redactFreeText(cameraController.statusError!)}',
      );
    }
    buf.writeln();

    buf.writeln('--- Saved Camera Profiles (Sanitized) ---');
    for (final profile in cameraController.savedCameras.all) {
      buf.writeln(
        '- brand=${profile.brand.name} '
        'ssid=${maskSsid(profile.wifiSsid)} '
        'bssid=${maskMacOrBssid(profile.wifiBssid)} '
        'hasPass=${profile.wifiPassphrase.isNotEmpty} '
        'bleId=${maskMacOrBssid(profile.bleDeviceId)} '
        'hasBleAuth=${profile.hasBleClientIdentity}',
      );
    }
    buf.writeln();

    buf.writeln('--- Enumerated USB Cameras ---');
    if (cameraController.usbCameras.isEmpty) {
      buf.writeln('(none; needsOtgHint=${cameraController.needsOtgToggleHint})');
    } else {
      for (final usb in cameraController.usbCameras) {
        buf.writeln(
          '- vid=0x${usb.vendorId.toRadixString(16).padLeft(4, '0')} '
          'pid=0x${usb.productId.toRadixString(16).padLeft(4, '0')} '
          'product=${usb.productName} hasPermission=${usb.hasPermission}',
        );
      }
    }
    buf.writeln();

    buf.writeln('--- BLE Companion & GPS Status ---');
    buf.writeln('bleConnected: ${bleController.isConnected}');
    buf.writeln('bleDeviceId: ${maskMacOrBssid(bleController.connectedDeviceId)}');
    buf.writeln('gpsSyncEnabled: ${bleController.isGpsSyncEnabled}');
    buf.writeln('hasLocationFix: ${bleController.hasRealLocationFix}');
    buf.writeln(
      'lastPushTimeUtc: ${bleController.lastPushTime?.toUtc().toIso8601String() ?? 'none'}',
    );
    if (bleController.lastError != null) {
      buf.writeln('bleLastError: ${redactFreeText(bleController.lastError!)}');
    }
    buf.writeln();

    buf.writeln('--- Recent Transfer Failures (up to $maxTaskErrorLines) ---');
    final failedTasks = cameraController.tasks
        .where((t) => t.status == TransferStatus.failed)
        .take(maxTaskErrorLines)
        .toList(growable: false);
    if (failedTasks.isEmpty) {
      buf.writeln('(none)');
    } else {
      for (final t in failedTasks) {
        buf.writeln(
          '- ${t.item.filename} (${t.item.formatTag}, ${t.item.sizeBytes}B, '
          'mode=${t.importMode.name}, rx=${t.bytesReceived}B, '
          'resumable=${t.resumableBytes}B): '
          '${redactFreeText(t.errorMessage ?? 'failed')}',
        );
      }
    }
    buf.writeln();

    buf.writeln('--- Recent BLE GATT Trace (Whitelist Redacted, max $maxGattLogLines) ---');
    // BleGpsController inserts newest entries at index 0; take newest 80 and emit chronologically.
    final recentLogs = bleController.logs
        .take(maxGattLogLines)
        .toList(growable: false)
        .reversed;
    for (final e in recentLogs) {
      final hexOrRedacted = formatSanitizedGattPayload(
        e.characteristicUuid,
        e.payload,
      );
      buf.writeln(
        '[${e.timestamp.toUtc().toIso8601String()}] '
        '${e.direction} ${e.characteristicUuid} '
        'payload=$hexOrRedacted | ${redactFreeText(e.note)}',
      );
    }

    var report = buf.toString();
    // Defense-in-depth literal scrubber: replace any remembered secret/identifier
    // that might still appear verbatim inside free-form errors or BLE trace notes.
    final replacements = <({String literal, String masked})>[];
    void addLiteral(String? raw, String masked) {
      final lit = raw?.trim() ?? '';
      if (lit.length >= 4) {
        replacements.add((literal: lit, masked: masked));
      }
    }

    for (final profile in cameraController.savedCameras.all) {
      addLiteral(profile.wifiPassphrase, '<redacted>');
      addLiteral(profile.wifiSsid, maskSsid(profile.wifiSsid));
      addLiteral(profile.bleDeviceName, maskSsid(profile.bleDeviceName));
      addLiteral(profile.wifiBssid, maskMacOrBssid(profile.wifiBssid));
      addLiteral(profile.bleDeviceId, maskMacOrBssid(profile.bleDeviceId));
    }
    addLiteral(
      bleController.connectedDeviceName,
      maskSsid(bleController.connectedDeviceName),
    );
    addLiteral(
      bleController.connectedDeviceId,
      maskMacOrBssid(bleController.connectedDeviceId),
    );
    replacements.sort((a, b) => b.literal.length.compareTo(a.literal.length));
    for (final entry in replacements) {
      report = report.replaceAll(entry.literal, entry.masked);
    }

    final encoded = utf8.encode(report);
    if (encoded.length > maxReportBytes) {
      final truncatedBytes = encoded.sublist(0, maxReportBytes - 32);
      report = '${utf8.decode(truncatedBytes, allowMalformed: true)}\n...<truncated>';
    }
    return report;
  }

  /// Writes the sanitized report to a temporary `.txt` file and invokes the
  /// native share sheet; falls back cleanly to copying into the clipboard.
  static Future<String> exportReport({
    required CameraSessionController cameraController,
    required BleGpsController bleController,
    ShutterDropNative? native,
  }) async {
    final plugin = native ?? ShutterDropNative.instance;
    Map<String, Object?> platformInfo = cameraController.devicePlatformInfo;
    if (platformInfo.isEmpty) {
      try {
        platformInfo = await plugin.getDevicePlatformInfo();
      } catch (_) {}
    }
    final report = buildSanitizedReport(
      cameraController: cameraController,
      bleController: bleController,
      platformInfo: platformInfo,
    );

    final now = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    final stamp =
        '${now.year}${two(now.month)}${two(now.day)}_${two(now.hour)}${two(now.minute)}';
    final filename = 'shutterdrop_diag_$stamp.txt';

    try {
      final target = await openDiskStreamTarget(filename);
      if (target != null) {
        await target.addChunk(Uint8List.fromList(utf8.encode(report)));
        await target.finish();
        final shared = await plugin.shareFile(
          filePath: target.path,
          mimeType: 'text/plain',
          text: 'ShutterDrop 连接诊断日志（已脱敏）',
        );
        if (shared) {
          return '已生成脱敏诊断日志（密码、定位与序列号已自动隐藏）';
        }
      }
    } catch (_) {
      // Fall through to clipboard copy fallback below.
    }

    await Clipboard.setData(ClipboardData(text: report));
    return '已复制脱敏诊断日志到剪贴板（密码、定位与序列号已自动隐藏）';
  }
}
