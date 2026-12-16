import 'dart:convert';
import 'dart:math';

import 'package:camera_core/camera_core.dart';
import 'package:flutter/foundation.dart';
import 'package:shutterdrop_native/shutterdrop_native.dart';

/// Persisted connection credentials and last-known transport metadata for a
/// user's camera so future "下载照片" taps can auto-reconnect without re-typing
/// SSIDs, passwords, or IP addresses.
class SavedCameraProfile {
  const SavedCameraProfile({
    required this.brand,
    required this.displayName,
    required this.wifiSsid,
    this.wifiPassphrase = '',
    required this.lastGatewayHost,
    this.wifiBssid,
    this.bleDeviceId,
    this.bleDeviceName,
    this.bleClientDeviceId,
    this.bleClientNonce,
    required this.lastConnectedAt,
  });

  final CameraBrand brand;
  final String displayName;
  final String wifiSsid;
  final String wifiPassphrase;
  final String lastGatewayHost;
  final String? wifiBssid;
  final String? bleDeviceId;
  final String? bleDeviceName;
  final int? bleClientDeviceId;
  final int? bleClientNonce;
  final DateTime lastConnectedAt;

  bool get hasWifiCredentials => wifiSsid.trim().isNotEmpty;
  bool get hasWifiBssid => normalizeWifiBssid(wifiBssid) != null;
  bool get hasBleDevice =>
      bleDeviceId != null && bleDeviceId!.trim().isNotEmpty;
  bool get hasBleClientIdentity =>
      bleClientDeviceId != null && bleClientNonce != null;

  static final RegExp _bssidPattern =
      RegExp(r'^[0-9a-fA-F]{2}(:[0-9a-fA-F]{2}){5}$');

  static String? normalizeWifiBssid(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final lower = trimmed.toLowerCase();
    if (lower == '02:00:00:00:00:00' ||
        lower == '00:00:00:00:00:00' ||
        lower == 'ff:ff:ff:ff:ff:ff') {
      return null;
    }
    if (!_bssidPattern.hasMatch(lower)) return null;
    final firstOctet = int.tryParse(lower.substring(0, 2), radix: 16);
    if (firstOctet == null || (firstOctet & 1) != 0) {
      return null;
    }
    return lower;
  }

  SavedCameraProfile copyWith({
    CameraBrand? brand,
    String? displayName,
    String? wifiSsid,
    String? wifiPassphrase,
    String? lastGatewayHost,
    String? wifiBssid,
    bool clearWifiBssid = false,
    String? bleDeviceId,
    String? bleDeviceName,
    int? bleClientDeviceId,
    int? bleClientNonce,
    DateTime? lastConnectedAt,
  }) {
    return SavedCameraProfile(
      brand: brand ?? this.brand,
      displayName: displayName ?? this.displayName,
      wifiSsid: wifiSsid ?? this.wifiSsid,
      wifiPassphrase: wifiPassphrase ?? this.wifiPassphrase,
      lastGatewayHost: lastGatewayHost ?? this.lastGatewayHost,
      wifiBssid:
          clearWifiBssid ? null : (normalizeWifiBssid(wifiBssid) ?? this.wifiBssid),
      bleDeviceId: bleDeviceId ?? this.bleDeviceId,
      bleDeviceName: bleDeviceName ?? this.bleDeviceName,
      bleClientDeviceId: bleClientDeviceId ?? this.bleClientDeviceId,
      bleClientNonce: bleClientNonce ?? this.bleClientNonce,
      lastConnectedAt: lastConnectedAt ?? this.lastConnectedAt,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'brand': brand.name,
        'displayName': displayName,
        'wifiSsid': wifiSsid,
        'wifiPassphrase': wifiPassphrase,
        'lastGatewayHost': lastGatewayHost,
        'wifiBssid': wifiBssid,
        'bleDeviceId': bleDeviceId,
        'bleDeviceName': bleDeviceName,
        'bleClientDeviceId': bleClientDeviceId,
        'bleClientNonce': bleClientNonce,
        'lastConnectedAt': lastConnectedAt.toUtc().toIso8601String(),
      };

  factory SavedCameraProfile.fromJson(Map<String, Object?> json) {
    final brandName = (json['brand'] ?? '').toString();
    final brand = CameraBrand.values.firstWhere(
      (b) => b.name == brandName,
      orElse: () => CameraBrand.nikon,
    );
    final rawTime = (json['lastConnectedAt'] ?? '').toString();
    final parsedTime = DateTime.tryParse(rawTime)?.toLocal() ?? DateTime.now();
    final bleId = (json['bleDeviceId'] as String?)?.trim();
    final bleName = (json['bleDeviceName'] as String?)?.trim();
    final rawBssid = json['wifiBssid'] as String?;
    final clientId = (json['bleClientDeviceId'] as num?)?.toInt();
    final clientNonce = (json['bleClientNonce'] as num?)?.toInt();
    return SavedCameraProfile(
      brand: brand,
      displayName: (json['displayName'] ?? brand.displayName).toString(),
      wifiSsid: (json['wifiSsid'] ?? '').toString(),
      wifiPassphrase: (json['wifiPassphrase'] ?? '').toString(),
      lastGatewayHost: (json['lastGatewayHost'] ?? '').toString(),
      wifiBssid: normalizeWifiBssid(rawBssid),
      bleDeviceId: (bleId != null && bleId.isNotEmpty) ? bleId : null,
      bleDeviceName: (bleName != null && bleName.isNotEmpty) ? bleName : null,
      bleClientDeviceId: clientId,
      bleClientNonce: clientNonce,
      lastConnectedAt: parsedTime,
    );
  }
}

/// Per-phone client identity persisted locally in SharedPreferences so each
/// phone presents a unique client name & 16-byte PTP/IP GUID to cameras
/// rather than colliding across multiple phones.
class DeviceClientIdentity {
  const DeviceClientIdentity({
    required this.clientName,
    required this.ptpIpGuid,
  });

  static const String storageTypeTag = 'device_identity_v1';

  final String clientName;
  final Uint8List ptpIpGuid;

  static String buildUniqueClientName(String rawDeviceName, Uint8List guid) {
    final buf = StringBuffer();
    var prevSpace = false;
    for (final rune in rawDeviceName.runes) {
      if (rune >= 0x20 && rune <= 0x7E) {
        final isSpace = rune == 0x20;
        if (isSpace) {
          if (buf.isNotEmpty && !prevSpace) {
            buf.writeCharCode(0x20);
          }
        } else {
          buf.writeCharCode(rune);
        }
        prevSpace = isSpace;
      }
    }
    var base = buf.toString().trim();
    final b0 = guid.isNotEmpty ? guid[0] : 0;
    final b1 = guid.length > 1 ? guid[1] : 0;
    final suffix =
        '${b0.toRadixString(16).padLeft(2, '0')}${b1.toRadixString(16).padLeft(2, '0')}'
            .toUpperCase();
    if (base.isEmpty) {
      return 'ShutterDrop-$suffix';
    }
    if (base.length > 26) {
      base = base.substring(0, 26).trimRight();
    }
    return '$base-$suffix';
  }

  Map<String, Object?> toJson() => <String, Object?>{
        '__type': storageTypeTag,
        'clientName': clientName,
        'ptpIpGuidHex': [
          for (final b in ptpIpGuid) b.toRadixString(16).padLeft(2, '0'),
        ].join(),
      };

  static DeviceClientIdentity? tryFromJson(Map<String, Object?> map) {
    if (map['__type'] != storageTypeTag) return null;
    final rawName = (map['clientName'] as String?)?.trim() ?? '';
    final rawHex = (map['ptpIpGuidHex'] as String?)?.trim() ?? '';
    if (rawName.isEmpty || rawHex.length != 32) return null;
    final guid = Uint8List(16);
    for (var i = 0; i < 16; i++) {
      final byteVal = int.tryParse(rawHex.substring(i * 2, i * 2 + 2), radix: 16);
      if (byteVal == null) return null;
      guid[i] = byteVal;
    }
    return DeviceClientIdentity(clientName: rawName, ptpIpGuid: guid);
  }
}

/// Stores remembered camera profiles in memory and persists them as JSON
/// entries through [ShutterDropNative] preferences so Web, Android, and unit
/// tests all work cleanly without direct `dart:io` imports.
class SavedCameraStore extends ChangeNotifier {
  SavedCameraStore({ShutterDropNative? native})
      : _native = native ?? ShutterDropNative.instance;

  static const String _storageKey = 'shutterdrop_saved_cameras_v1';

  final ShutterDropNative _native;
  final Map<CameraBrand, SavedCameraProfile> _byBrand = {};
  DeviceClientIdentity? _clientIdentity;
  bool _loaded = false;
  Future<void>? _loadFuture;
  bool _disposed = false;
  String? _lastPersistenceError;

  bool get isLoaded => _loaded;
  DeviceClientIdentity? get clientIdentity => _clientIdentity;
  String? get lastPersistenceError => _lastPersistenceError;

  List<SavedCameraProfile> get all {
    final items = _byBrand.values.toList(growable: false);
    items.sort((a, b) => b.lastConnectedAt.compareTo(a.lastConnectedAt));
    return items;
  }

  SavedCameraProfile? get mostRecent => all.isEmpty ? null : all.first;

  SavedCameraProfile? forBrand(CameraBrand brand) => _byBrand[brand];

  void _safeNotify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  Future<void> load() {
    if (_loaded) return Future<void>.value();
    final inflight = _loadFuture;
    if (inflight != null) return inflight;
    final future = _loadInternal();
    _loadFuture = future;
    return future;
  }

  Future<void> _loadInternal() async {
    try {
      final rawEntries = await _native.getStringListStrict(_storageKey);
      for (final entry in rawEntries) {
        try {
          final decoded = jsonDecode(entry);
          if (decoded is Map) {
            final map = decoded.map(
              (key, value) => MapEntry(key.toString(), value as Object?),
            );
            if (map['__type'] == DeviceClientIdentity.storageTypeTag) {
              final parsedIdentity = DeviceClientIdentity.tryFromJson(map);
              if (parsedIdentity != null) {
                _clientIdentity = parsedIdentity;
              }
              continue;
            }
            final profile = SavedCameraProfile.fromJson(map);
            final existing = _byBrand[profile.brand];
            if (existing == null ||
                profile.lastConnectedAt.isAfter(existing.lastConnectedAt)) {
              _byBrand[profile.brand] = profile;
            }
          }
        } catch (e) {
          _lastPersistenceError = 'Skipped malformed saved camera entry: $e';
        }
      }
      _loaded = true;
      _safeNotify();
    } catch (e) {
      _lastPersistenceError = 'Load saved cameras fallback to memory: $e';
    } finally {
      _loadFuture = null;
    }
  }

  Future<DeviceClientIdentity> getOrCreateClientIdentity() async {
    if (!_loaded) {
      await load();
    }
    final existing = _clientIdentity;
    if (existing != null) {
      return existing;
    }
    final rng = Random.secure();
    final bytes = Uint8List.fromList(
      List<int>.generate(16, (_) => rng.nextInt(256)),
    );
    bytes[6] = (bytes[6] & 0x0F) | 0x40;
    bytes[8] = (bytes[8] & 0x3F) | 0x80;
    var rawName = '';
    try {
      rawName = (await _native.getCapabilities()).deviceName;
    } catch (_) {}
    final created = DeviceClientIdentity(
      clientName: DeviceClientIdentity.buildUniqueClientName(rawName, bytes),
      ptpIpGuid: bytes,
    );
    _clientIdentity = created;
    await _persist();
    return created;
  }

  /// Remembers or merges a camera profile for its brand. Preserves previously
  /// saved Wi-Fi or BLE fields when the new connection only updated one side.
  ///
  /// When [overwriteEmptyPassphrase] is `true` (e.g., from an explicit user
  /// Wi-Fi form or QR payload), an empty [profile.wifiPassphrase] explicitly
  /// clears any previously saved passphrase.
  Future<void> upsert(
    SavedCameraProfile profile, {
    bool overwriteEmptyPassphrase = false,
  }) async {
    await load();
    return rememberCamera(
      profile,
      overwriteEmptyPassphrase: overwriteEmptyPassphrase,
    );
  }

  Future<void> rememberCamera(
    SavedCameraProfile profile, {
    bool overwriteEmptyPassphrase = false,
  }) async {
    await load();
    final existing = _byBrand[profile.brand];
    final normalizedIncomingBssid =
        SavedCameraProfile.normalizeWifiBssid(profile.wifiBssid);
    final incomingSsid = profile.wifiSsid.trim();
    final existingSsid = existing?.wifiSsid.trim() ?? '';
    final ssidChanged = existing != null &&
        incomingSsid.isNotEmpty &&
        existingSsid.isNotEmpty &&
        incomingSsid != existingSsid;
    final merged = existing == null
        ? profile.copyWith(
            wifiBssid: normalizedIncomingBssid,
            clearWifiBssid: normalizedIncomingBssid == null,
          )
        : SavedCameraProfile(
            brand: profile.brand,
            displayName: profile.displayName.trim().isNotEmpty
                ? profile.displayName.trim()
                : existing.displayName,
            wifiSsid: incomingSsid.isNotEmpty
                ? incomingSsid
                : existing.wifiSsid,
            wifiPassphrase:
                (overwriteEmptyPassphrase || profile.wifiPassphrase.isNotEmpty)
                    ? profile.wifiPassphrase
                    : existing.wifiPassphrase,
            lastGatewayHost: profile.lastGatewayHost.trim().isNotEmpty
                ? profile.lastGatewayHost.trim()
                : existing.lastGatewayHost,
            wifiBssid: normalizedIncomingBssid ??
                (ssidChanged
                    ? null
                    : SavedCameraProfile.normalizeWifiBssid(existing.wifiBssid)),
            bleDeviceId: (profile.bleDeviceId != null &&
                    profile.bleDeviceId!.trim().isNotEmpty)
                ? profile.bleDeviceId!.trim()
                : existing.bleDeviceId,
            bleDeviceName: (profile.bleDeviceName != null &&
                    profile.bleDeviceName!.trim().isNotEmpty)
                ? profile.bleDeviceName!.trim()
                : existing.bleDeviceName,
            bleClientDeviceId:
                profile.bleClientDeviceId ?? existing.bleClientDeviceId,
            bleClientNonce: profile.bleClientNonce ?? existing.bleClientNonce,
            lastConnectedAt: profile.lastConnectedAt,
          );

    _byBrand[merged.brand] = merged;
    _safeNotify();
    await _persist();
  }

  Future<void> clearWifiBssid(CameraBrand brand) async {
    await load();
    final existing = _byBrand[brand];
    if (existing == null || existing.wifiBssid == null) return;
    _byBrand[brand] = existing.copyWith(clearWifiBssid: true);
    _safeNotify();
    await _persist();
  }

  Future<void> removeBrand(CameraBrand brand) async {
    await load();
    if (_byBrand.remove(brand) == null) return;
    _safeNotify();
    await _persist();
  }

  Future<void> clear() async {
    await load();
    if (_byBrand.isEmpty) return;
    _byBrand.clear();
    _safeNotify();
    await _persist();
  }

  Future<void> _persist() async {
    if (!_loaded) {
      _lastPersistenceError =
          'Skipped persisting saved cameras because initial load has not succeeded';
      return;
    }
    try {
      final encoded = <String>[
        if (_clientIdentity != null) jsonEncode(_clientIdentity!.toJson()),
        ..._byBrand.values.map((profile) => jsonEncode(profile.toJson())),
      ];
      await _native.setStringListStrict(_storageKey, encoded);
      _lastPersistenceError = null;
    } catch (e) {
      _lastPersistenceError = 'Persist saved cameras failed: $e';
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
