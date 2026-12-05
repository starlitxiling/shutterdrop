import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

/// Canon BLE GATT service and characteristic UUIDs for camera handshake and
/// Wi-Fi AP wake-up (`00010000` / `00020000`).
abstract final class CanonBleUuids {
  /// Bluetooth SIG Company Identifier for Canon Inc.
  static const int companyId = 0x01A9;

  /// Handshake / pairing service (`00010000`).
  static const String handshakeService =
      '00010000-0000-1000-0000-d8492fffa821';

  /// Handshake client name & confirmation characteristic (`00010006`).
  static const String handshakeCharacteristic =
      '00010006-0000-1000-0000-d8492fffa821';

  /// Wi-Fi AP control & credential service (`00020000`).
  static const String wifiService = '00020000-0000-1000-0000-d8492fffa821';

  /// Wi-Fi AP command characteristic (`00020002`).
  static const String wifiCommandCharacteristic =
      '00020002-0000-1000-0000-d8492fffa821';

  /// Wi-Fi AP status notification characteristic (`00020003`).
  static const String wifiStatusCharacteristic =
      '00020003-0000-1000-0000-d8492fffa821';

  /// Wi-Fi AP SSID characteristic (`00020004`).
  static const String wifiSsidCharacteristic =
      '00020004-0000-1000-0000-d8492fffa821';

  /// Wi-Fi AP passphrase characteristic (`00020006`).
  static const String wifiPasswordCharacteristic =
      '00020006-0000-1000-0000-d8492fffa821';
}

/// High-level state reported by Canon `00020003` status notifications.
enum CanonBleWifiState {
  stopped,
  preparing,
  ready,
  error,
  unknown,
}

/// Parsed Canon `00020003` Wi-Fi AP status notification.
class CanonBleWifiStatus {
  const CanonBleWifiStatus({
    required this.state,
    required this.rawBytes,
    this.code,
    this.subCode,
  });

  final CanonBleWifiState state;
  final Uint8List rawBytes;
  final int? code;
  final int? subCode;

  bool get isReady => state == CanonBleWifiState.ready;
  bool get isPreparing => state == CanonBleWifiState.preparing;
  bool get isStopped => state == CanonBleWifiState.stopped;
  bool get isError => state == CanonBleWifiState.error;

  @override
  String toString() =>
      'CanonBleWifiStatus(state: $state, code: $code, subCode: $subCode)';
}

/// Execution phase of [CanonBleWakeupDriver].
enum CanonBleWakeupPhase {
  idle,
  handshaking,
  subscribing,
  preparingWifi,
  startingWifi,
  waitingReady,
  readingCredentials,
  ready,
  stopping,
  stopped,
  failed,
}

/// Wi-Fi AP credentials and status returned by a Canon BLE wake-up.
class CanonWifiWakeResult {
  const CanonWifiWakeResult({
    required this.ssid,
    required this.passphrase,
    required this.statusBytes,
    this.status,
  });

  final String ssid;
  final String passphrase;
  final Uint8List statusBytes;
  final CanonBleWifiStatus? status;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! CanonWifiWakeResult) return false;
    if (ssid != other.ssid || passphrase != other.passphrase) return false;
    if (statusBytes.length != other.statusBytes.length) return false;
    for (var i = 0; i < statusBytes.length; i++) {
      if (statusBytes[i] != other.statusBytes[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode =>
      Object.hash(ssid, passphrase, Object.hashAll(statusBytes));

  @override
  String toString() =>
      'CanonWifiWakeResult(ssid: $ssid, status: ${status?.state})';
}

/// Exception thrown when the Canon BLE wake-up sequence fails.
class CanonBleWakeupException implements Exception {
  const CanonBleWakeupException(
    this.message, {
    this.phase,
    this.status,
    this.cause,
  });

  final String message;
  final CanonBleWakeupPhase? phase;
  final CanonBleWifiStatus? status;
  final Object? cause;

  @override
  String toString() =>
      'CanonBleWakeupException($message, phase: $phase, status: $status)';
}

/// Timeout thrown while waiting for a Canon `00020003` Wi-Fi status notification.
class CanonBleWakeupTimeoutException extends CanonBleWakeupException
    implements TimeoutException {
  const CanonBleWakeupTimeoutException(
    super.message, {
    required this.duration,
    super.phase,
    super.status,
    super.cause,
  });

  @override
  final Duration? duration;

  @override
  String toString() =>
      'CanonBleWakeupTimeoutException($message, duration: $duration, phase: $phase)';
}

/// Binary payload builders and parsers for Canon BLE handshake and Wi-Fi AP control.
abstract final class CanonBleCodec {
  static const int handshakeNameOpcode = 0x03;
  static const int handshakeAckOpcode = 0x04;
  static const int handshakeConfirmOpcode = 0x05;

  static const int stopWifiOpcode = 0x00;
  static const int startWifiOpcode = 0x01;
  static const int prepareWifiOpcode = 0x0A;

  static final RegExp _edgeControlChars = RegExp(r'^[\x00-\x1F\x7F]+|[\x00-\x1F\x7F]+$');

  /// Command written to `00020002` to prepare Wi-Fi AP credentials (`[0x0A]`).
  static Uint8List get prepareWifiCommand =>
      Uint8List.fromList(const <int>[prepareWifiOpcode]);

  /// Command written to `00020002` to start the camera Wi-Fi AP (`[0x01]`).
  static Uint8List get startWifiCommand =>
      Uint8List.fromList(const <int>[startWifiOpcode]);

  /// Command written to `00020002` to stop the camera Wi-Fi AP (`[0x00]`).
  static Uint8List get stopWifiCommand =>
      Uint8List.fromList(const <int>[stopWifiOpcode]);

  /// Handshake acknowledgement command (`[0x04]`) for `00010006`.
  static Uint8List get handshakeAckCommand =>
      Uint8List.fromList(const <int>[handshakeAckOpcode]);

  /// Handshake confirmation command (`[0x05]`) for `00010006`.
  static Uint8List get handshakeConfirmCommand =>
      Uint8List.fromList(const <int>[handshakeConfirmOpcode]);

  /// Builds `[0x03] + UTF-8(clientName)` for `00010006` handshake registration.
  static Uint8List buildHandshakeNamePayload(String clientName) {
    final nameBytes = utf8.encode(clientName);
    final payload = Uint8List(1 + nameBytes.length);
    payload[0] = handshakeNameOpcode;
    payload.setRange(1, payload.length, nameBytes);
    return payload;
  }

  /// Builds a `00010006` ack payload (`[0x04]` plus optional [extraBytes]).
  static Uint8List buildHandshakeAckPayload([List<int> extraBytes = const <int>[]]) {
    final payload = Uint8List(1 + extraBytes.length);
    payload[0] = handshakeAckOpcode;
    payload.setRange(1, payload.length, extraBytes);
    return payload;
  }

  /// Builds a `00010006` confirm payload (`[0x05]` plus optional [extraBytes]).
  static Uint8List buildHandshakeConfirmPayload([
    List<int> extraBytes = const <int>[],
  ]) {
    final payload = Uint8List(1 + extraBytes.length);
    payload[0] = handshakeConfirmOpcode;
    payload.setRange(1, payload.length, extraBytes);
    return payload;
  }

  /// Leniently decodes a GATT credential byte buffer (SSID or passphrase) as UTF-8,
  /// truncating at the first NUL byte and stripping leading/trailing control chars.
  static String parseCredentialString(Uint8List bytes) {
    if (bytes.isEmpty) {
      return '';
    }
    final nulIndex = bytes.indexOf(0x00);
    final effective = nulIndex >= 0 ? bytes.sublist(0, nulIndex) : bytes;
    if (effective.isEmpty) {
      return '';
    }
    final decoded = utf8.decode(effective, allowMalformed: true);
    return decoded.replaceAll(_edgeControlChars, '');
  }

  /// Parses a notification payload from `00020003` (`wifiStatusCharacteristic`).
  static CanonBleWifiStatus parseWifiStatus(Uint8List bytes) {
    final copy = Uint8List.fromList(bytes);
    if (copy.isEmpty) {
      return CanonBleWifiStatus(
        state: CanonBleWifiState.unknown,
        rawBytes: copy,
      );
    }

    final code = copy[0];
    final subCode = copy.length > 1 ? copy[1] : null;

    if (code >= 0x80 || (subCode != null && subCode >= 0x80)) {
      return CanonBleWifiStatus(
        state: CanonBleWifiState.error,
        rawBytes: copy,
        code: code,
        subCode: subCode,
      );
    }

    final state = switch (code) {
      0x00 => CanonBleWifiState.stopped,
      0x01 || 0x02 => CanonBleWifiState.ready,
      0x03 || 0x0A => CanonBleWifiState.preparing,
      _ => CanonBleWifiState.unknown,
    };

    return CanonBleWifiStatus(
      state: state,
      rawBytes: copy,
      code: code,
      subCode: subCode,
    );
  }
}

typedef CanonEnableNotifications = Future<void> Function(
  String serviceUuid,
  String characteristicUuid,
);

typedef CanonWriteCharacteristic = Future<void> Function(
  String serviceUuid,
  String characteristicUuid,
  Uint8List value,
);

typedef CanonReadCharacteristic = Future<Uint8List> Function(
  String serviceUuid,
  String characteristicUuid,
);

typedef CanonWaitForStatusNotification = Future<Uint8List> Function(
  String serviceUuid,
  String characteristicUuid,
  Duration timeout,
);

/// Pure-Dart async state machine implementing Canon's BLE Wi-Fi AP wake-up
/// (`00010000` optional handshake -> `00020003` notify -> `[0x0A]` -> `[0x01]`
/// -> ready status -> read `00020004` SSID & `00020006` password).
class CanonBleWakeupDriver {
  CanonBleWakeupDriver({
    required this.enableNotifications,
    required this.writeCharacteristic,
    required this.readCharacteristic,
    required this.waitForStatusNotification,
    this.clientName = 'ShutterDrop',
    this.statusTimeout = const Duration(seconds: 15),
    this.performHandshake = true,
    this.sendHandshakeAck = false,
    this.sendHandshakeConfirm = false,
    this.maxPreparingNotifications = 8,
    this.onPhaseChanged,
  }) : assert(maxPreparingNotifications > 0);

  final CanonEnableNotifications enableNotifications;
  final CanonWriteCharacteristic writeCharacteristic;
  final CanonReadCharacteristic readCharacteristic;
  final CanonWaitForStatusNotification waitForStatusNotification;
  final String clientName;
  final Duration statusTimeout;
  final bool performHandshake;
  final bool sendHandshakeAck;
  final bool sendHandshakeConfirm;
  final int maxPreparingNotifications;
  final void Function(CanonBleWakeupPhase phase)? onPhaseChanged;

  CanonBleWakeupPhase _phase = CanonBleWakeupPhase.idle;
  bool _busy = false;

  CanonBleWakeupPhase get phase => _phase;

  void _setPhase(CanonBleWakeupPhase next) {
    _phase = next;
    onPhaseChanged?.call(next);
  }

  /// Runs the Canon BLE Wi-Fi AP wake-up sequence and returns the AP credentials.
  Future<CanonWifiWakeResult> wakeup() async {
    if (_busy) {
      throw CanonBleWakeupException(
        'Canon BLE wake-up already in progress (phase: $_phase)',
        phase: _phase,
      );
    }
    _busy = true;
    try {
      if (performHandshake) {
        _setPhase(CanonBleWakeupPhase.handshaking);
        final effectiveName =
            clientName.trim().isEmpty ? 'ShutterDrop' : clientName.trim();
        await writeCharacteristic(
          CanonBleUuids.handshakeService,
          CanonBleUuids.handshakeCharacteristic,
          CanonBleCodec.buildHandshakeNamePayload(effectiveName),
        );
        if (sendHandshakeAck) {
          await writeCharacteristic(
            CanonBleUuids.handshakeService,
            CanonBleUuids.handshakeCharacteristic,
            CanonBleCodec.handshakeAckCommand,
          );
        }
        if (sendHandshakeConfirm) {
          await writeCharacteristic(
            CanonBleUuids.handshakeService,
            CanonBleUuids.handshakeCharacteristic,
            CanonBleCodec.handshakeConfirmCommand,
          );
        }
      }

      _setPhase(CanonBleWakeupPhase.subscribing);
      await enableNotifications(
        CanonBleUuids.wifiService,
        CanonBleUuids.wifiStatusCharacteristic,
      );

      _setPhase(CanonBleWakeupPhase.preparingWifi);
      await writeCharacteristic(
        CanonBleUuids.wifiService,
        CanonBleUuids.wifiCommandCharacteristic,
        CanonBleCodec.prepareWifiCommand,
      );

      _setPhase(CanonBleWakeupPhase.startingWifi);
      await writeCharacteristic(
        CanonBleUuids.wifiService,
        CanonBleUuids.wifiCommandCharacteristic,
        CanonBleCodec.startWifiCommand,
      );

      _setPhase(CanonBleWakeupPhase.waitingReady);
      final readyStatus = await _awaitReadyStatus();

      _setPhase(CanonBleWakeupPhase.readingCredentials);
      final ssidBytes = await readCharacteristic(
        CanonBleUuids.wifiService,
        CanonBleUuids.wifiSsidCharacteristic,
      );
      final passwordBytes = await readCharacteristic(
        CanonBleUuids.wifiService,
        CanonBleUuids.wifiPasswordCharacteristic,
      );

      final ssid = CanonBleCodec.parseCredentialString(ssidBytes);
      final passphrase = CanonBleCodec.parseCredentialString(passwordBytes);

      if (ssid.isEmpty) {
        throw CanonBleWakeupException(
          'Canon camera returned an empty Wi-Fi SSID (00020004)',
          phase: _phase,
          status: readyStatus,
        );
      }
      if (passphrase.isEmpty) {
        throw CanonBleWakeupException(
          'Canon camera returned an empty Wi-Fi password (00020006)',
          phase: _phase,
          status: readyStatus,
        );
      }

      _setPhase(CanonBleWakeupPhase.ready);
      return CanonWifiWakeResult(
        ssid: ssid,
        passphrase: passphrase,
        statusBytes: Uint8List.fromList(readyStatus.rawBytes),
        status: readyStatus,
      );
    } on CanonBleWakeupException {
      _setPhase(CanonBleWakeupPhase.failed);
      rethrow;
    } catch (error) {
      final failedPhase = _phase;
      _setPhase(CanonBleWakeupPhase.failed);
      throw CanonBleWakeupException(
        'Canon BLE wake-up failed during $failedPhase: $error',
        phase: failedPhase,
        cause: error,
      );
    } finally {
      _busy = false;
    }
  }

  Future<CanonBleWifiStatus> _awaitReadyStatus() async {
    final stopwatch = Stopwatch()..start();

    for (var attempt = 0; attempt <= maxPreparingNotifications; attempt++) {
      final elapsed = stopwatch.elapsed;
      final remaining = statusTimeout - elapsed;
      if (remaining <= Duration.zero) {
        throw CanonBleWakeupTimeoutException(
          'Timed out waiting for Canon Wi-Fi AP ready notification',
          duration: statusTimeout,
          phase: _phase,
        );
      }

      final Uint8List statusBytes;
      try {
        statusBytes = await waitForStatusNotification(
          CanonBleUuids.wifiService,
          CanonBleUuids.wifiStatusCharacteristic,
          remaining,
        ).timeout(remaining);
      } on TimeoutException catch (e) {
        throw CanonBleWakeupTimeoutException(
          'Timed out waiting for Canon Wi-Fi AP ready notification',
          duration: statusTimeout,
          phase: _phase,
          cause: e,
        );
      }

      final status = CanonBleCodec.parseWifiStatus(statusBytes);
      if (status.isReady) {
        return status;
      }
      if (status.isError) {
        throw CanonBleWakeupException(
          'Canon Wi-Fi AP reported error status ${status.code}',
          phase: _phase,
          status: status,
        );
      }
      if (status.isStopped) {
        throw CanonBleWakeupException(
          'Canon Wi-Fi AP reported stopped status before becoming ready',
          phase: _phase,
          status: status,
        );
      }
      if (status.isPreparing) {
        continue;
      }

      throw CanonBleWakeupException(
        'Unexpected Canon Wi-Fi status notification payload: ${status.rawBytes}',
        phase: _phase,
        status: status,
      );
    }

    throw CanonBleWakeupTimeoutException(
      'Exceeded $maxPreparingNotifications preparing status notifications without ready',
      duration: statusTimeout,
      phase: _phase,
    );
  }

  /// Sends `[0x00]` to `00020002` to tear down the camera Wi-Fi AP.
  Future<void> stopWifiAp() async {
    if (_busy) {
      throw CanonBleWakeupException(
        'Cannot stop Canon Wi-Fi AP while operation is in progress (phase: $_phase)',
        phase: _phase,
      );
    }
    _busy = true;
    _setPhase(CanonBleWakeupPhase.stopping);
    try {
      await writeCharacteristic(
        CanonBleUuids.wifiService,
        CanonBleUuids.wifiCommandCharacteristic,
        CanonBleCodec.stopWifiCommand,
      );
      _setPhase(CanonBleWakeupPhase.stopped);
    } catch (error) {
      _setPhase(CanonBleWakeupPhase.failed);
      if (error is CanonBleWakeupException) rethrow;
      throw CanonBleWakeupException(
        'Failed to stop Canon Wi-Fi AP: $error',
        phase: CanonBleWakeupPhase.stopping,
        cause: error,
      );
    } finally {
      _busy = false;
    }
  }
}
