import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:camera_drivers/src/canon/canon_ble_wakeup.dart';
import 'package:camera_drivers/src/sony/sony_ble_adv.dart';
import 'package:test/test.dart';

void main() {
  group('CanonBleUuids & CanonBleCodec', () {
    test('exposes verified Canon BLE company ID and GATT UUIDs', () {
      expect(CanonBleUuids.companyId, 0x01A9);
      expect(
        CanonBleUuids.handshakeService,
        '00010000-0000-1000-0000-d8492fffa821',
      );
      expect(
        CanonBleUuids.handshakeCharacteristic,
        '00010006-0000-1000-0000-d8492fffa821',
      );
      expect(
        CanonBleUuids.wifiService,
        '00020000-0000-1000-0000-d8492fffa821',
      );
      expect(
        CanonBleUuids.wifiCommandCharacteristic,
        '00020002-0000-1000-0000-d8492fffa821',
      );
      expect(
        CanonBleUuids.wifiStatusCharacteristic,
        '00020003-0000-1000-0000-d8492fffa821',
      );
      expect(
        CanonBleUuids.wifiSsidCharacteristic,
        '00020004-0000-1000-0000-d8492fffa821',
      );
      expect(
        CanonBleUuids.wifiPasswordCharacteristic,
        '00020006-0000-1000-0000-d8492fffa821',
      );
    });

    test('builds Wi-Fi commands and handshake payloads', () {
      expect(CanonBleCodec.prepareWifiCommand, equals(<int>[0x0A]));
      expect(CanonBleCodec.startWifiCommand, equals(<int>[0x01]));
      expect(CanonBleCodec.stopWifiCommand, equals(<int>[0x00]));
      expect(CanonBleCodec.handshakeAckCommand, equals(<int>[0x04]));
      expect(CanonBleCodec.handshakeConfirmCommand, equals(<int>[0x05]));

      final handshakePayload =
          CanonBleCodec.buildHandshakeNamePayload('ShutterDrop');
      expect(handshakePayload[0], 0x03);
      expect(
        utf8.decode(handshakePayload.sublist(1)),
        'ShutterDrop',
      );
      expect(
        CanonBleCodec.buildHandshakeAckPayload(<int>[0x01]),
        equals(<int>[0x04, 0x01]),
      );
      expect(
        CanonBleCodec.buildHandshakeConfirmPayload(<int>[0x02]),
        equals(<int>[0x05, 0x02]),
      );
    });

    test('parseCredentialString strips NULs, trailing garbage, and control chars',
        () {
      expect(
        CanonBleCodec.parseCredentialString(
          Uint8List.fromList(utf8.encode('EOSR5-1234\x00\x00\x00')),
        ),
        'EOSR5-1234',
      );
      expect(
        CanonBleCodec.parseCredentialString(
          Uint8List.fromList(<int>[
            ...utf8.encode('MyPass!9\r\n'),
            0x00,
            0xFF,
            0xFE,
          ]),
        ),
        'MyPass!9',
      );
      expect(
        CanonBleCodec.parseCredentialString(
          Uint8List.fromList(<int>[0x41, 0xFF, 0x42, 0x0A]),
        ),
        'A\uFFFDB',
      );
      expect(CanonBleCodec.parseCredentialString(Uint8List(0)), '');
      expect(
        CanonBleCodec.parseCredentialString(Uint8List.fromList(<int>[0, 0, 0])),
        '',
      );
    });

    test('parseWifiStatus decodes ready, preparing, stopped, error, and unknown',
        () {
      expect(
        CanonBleCodec.parseWifiStatus(Uint8List.fromList(<int>[0x01])).isReady,
        isTrue,
      );
      expect(
        CanonBleCodec.parseWifiStatus(Uint8List.fromList(<int>[0x02, 0x00]))
            .isReady,
        isTrue,
      );
      expect(
        CanonBleCodec.parseWifiStatus(Uint8List.fromList(<int>[0x0A]))
            .isPreparing,
        isTrue,
      );
      expect(
        CanonBleCodec.parseWifiStatus(Uint8List.fromList(<int>[0x03]))
            .isPreparing,
        isTrue,
      );
      expect(
        CanonBleCodec.parseWifiStatus(Uint8List.fromList(<int>[0x00]))
            .isStopped,
        isTrue,
      );
      expect(
        CanonBleCodec.parseWifiStatus(Uint8List.fromList(<int>[0xFF])).isError,
        isTrue,
      );
      expect(
        CanonBleCodec.parseWifiStatus(Uint8List.fromList(<int>[0x01, 0x80]))
            .isError,
        isTrue,
      );
      expect(
        CanonBleCodec.parseWifiStatus(Uint8List.fromList(<int>[0x42])).state,
        CanonBleWifiState.unknown,
      );
      expect(
        CanonBleCodec.parseWifiStatus(Uint8List(0)).state,
        CanonBleWifiState.unknown,
      );
    });
  });

  group('CanonBleWakeupDriver', () {
    test('executes full handshake -> subscribe -> 0x0A -> 0x01 -> read credentials',
        () async {
      final log = <String>[];
      final phases = <CanonBleWakeupPhase>[];
      final notifications = <Uint8List>[
        Uint8List.fromList(<int>[0x0A]),
        Uint8List.fromList(<int>[0x02, 0x00]),
      ];

      final driver = CanonBleWakeupDriver(
        clientName: 'Pixel-9',
        onPhaseChanged: phases.add,
        enableNotifications: (service, char) async {
          log.add('notify:$service:$char');
        },
        writeCharacteristic: (service, char, value) async {
          final hex = value
              .map((b) => b.toRadixString(16).padLeft(2, '0'))
              .join(',');
          log.add('write:$service:$char:$hex');
        },
        waitForStatusNotification: (service, char, timeout) async {
          log.add('wait:$service:$char');
          return notifications.removeAt(0);
        },
        readCharacteristic: (service, char) async {
          log.add('read:$service:$char');
          if (char == CanonBleUuids.wifiSsidCharacteristic) {
            return Uint8List.fromList(utf8.encode('EOSR5_WIFI\x00\x00'));
          }
          if (char == CanonBleUuids.wifiPasswordCharacteristic) {
            return Uint8List.fromList(utf8.encode('87654321\r\n\x00'));
          }
          throw StateError('Unexpected read char: $char');
        },
      );

      final result = await driver.wakeup();
      expect(result.ssid, 'EOSR5_WIFI');
      expect(result.passphrase, '87654321');
      expect(result.statusBytes, equals(<int>[0x02, 0x00]));
      expect(result.status?.isReady, isTrue);
      expect(driver.phase, CanonBleWakeupPhase.ready);

      final expectedNameHex = CanonBleCodec.buildHandshakeNamePayload('Pixel-9')
          .map((b) => b.toRadixString(16).padLeft(2, '0'))
          .join(',');

      expect(
        log,
        equals(<String>[
          'write:${CanonBleUuids.handshakeService}:${CanonBleUuids.handshakeCharacteristic}:$expectedNameHex',
          'notify:${CanonBleUuids.wifiService}:${CanonBleUuids.wifiStatusCharacteristic}',
          'write:${CanonBleUuids.wifiService}:${CanonBleUuids.wifiCommandCharacteristic}:0a',
          'write:${CanonBleUuids.wifiService}:${CanonBleUuids.wifiCommandCharacteristic}:01',
          'wait:${CanonBleUuids.wifiService}:${CanonBleUuids.wifiStatusCharacteristic}',
          'wait:${CanonBleUuids.wifiService}:${CanonBleUuids.wifiStatusCharacteristic}',
          'read:${CanonBleUuids.wifiService}:${CanonBleUuids.wifiSsidCharacteristic}',
          'read:${CanonBleUuids.wifiService}:${CanonBleUuids.wifiPasswordCharacteristic}',
        ]),
      );
      expect(
        phases,
        equals(<CanonBleWakeupPhase>[
          CanonBleWakeupPhase.handshaking,
          CanonBleWakeupPhase.subscribing,
          CanonBleWakeupPhase.preparingWifi,
          CanonBleWakeupPhase.startingWifi,
          CanonBleWakeupPhase.waitingReady,
          CanonBleWakeupPhase.readingCredentials,
          CanonBleWakeupPhase.ready,
        ]),
      );

      await driver.stopWifiAp();
      expect(driver.phase, CanonBleWakeupPhase.stopped);
      expect(
        log.last,
        'write:${CanonBleUuids.wifiService}:${CanonBleUuids.wifiCommandCharacteristic}:00',
      );
    });

    test('supports skipping handshake or sending ack + confirm bytes', () async {
      final writes = <String>[];
      final driverNoHandshake = CanonBleWakeupDriver(
        performHandshake: false,
        enableNotifications: (_, __) async {},
        writeCharacteristic: (_, char, value) async {
          writes.add('$char:${value.length}');
        },
        waitForStatusNotification: (_, __, ___) async =>
            Uint8List.fromList(<int>[0x01]),
        readCharacteristic: (_, char) async => Uint8List.fromList(
          utf8.encode(
            char == CanonBleUuids.wifiSsidCharacteristic ? 'EOS_R6' : 'pass1234',
          ),
        ),
      );
      final res = await driverNoHandshake.wakeup();
      expect(res.ssid, 'EOS_R6');
      expect(
        writes.any((w) => w.startsWith(CanonBleUuids.handshakeCharacteristic)),
        isFalse,
      );

      final handshakeWrites = <Uint8List>[];
      final driverAckConfirm = CanonBleWakeupDriver(
        sendHandshakeAck: true,
        sendHandshakeConfirm: true,
        enableNotifications: (_, __) async {},
        writeCharacteristic: (_, char, value) async {
          if (char == CanonBleUuids.handshakeCharacteristic) {
            handshakeWrites.add(value);
          }
        },
        waitForStatusNotification: (_, __, ___) async =>
            Uint8List.fromList(<int>[0x01]),
        readCharacteristic: (_, char) async => Uint8List.fromList(
          utf8.encode(
            char == CanonBleUuids.wifiSsidCharacteristic ? 'EOS_R6' : 'pass1234',
          ),
        ),
      );
      await driverAckConfirm.wakeup();
      expect(handshakeWrites.length, 3);
      expect(handshakeWrites[0][0], 0x03);
      expect(handshakeWrites[1], equals(<int>[0x04]));
      expect(handshakeWrites[2], equals(<int>[0x05]));
    });

    test('fails cleanly when SSID or password is empty', () async {
      CanonBleWakeupDriver buildDriver({
        required Uint8List ssid,
        required Uint8List password,
      }) {
        return CanonBleWakeupDriver(
          performHandshake: false,
          enableNotifications: (_, __) async {},
          writeCharacteristic: (_, __, ___) async {},
          waitForStatusNotification: (_, __, ___) async =>
              Uint8List.fromList(<int>[0x01]),
          readCharacteristic: (_, char) async =>
              char == CanonBleUuids.wifiSsidCharacteristic ? ssid : password,
        );
      }

      final emptySsidDriver = buildDriver(
        ssid: Uint8List.fromList(<int>[0x00, 0x00]),
        password: Uint8List.fromList(utf8.encode('12345678')),
      );
      await expectLater(
        emptySsidDriver.wakeup(),
        throwsA(
          isA<CanonBleWakeupException>().having(
            (e) => e.phase,
            'phase',
            CanonBleWakeupPhase.readingCredentials,
          ),
        ),
      );
      expect(emptySsidDriver.phase, CanonBleWakeupPhase.failed);

      final emptyPassDriver = buildDriver(
        ssid: Uint8List.fromList(utf8.encode('EOSR5')),
        password: Uint8List(0),
      );
      await expectLater(
        emptyPassDriver.wakeup(),
        throwsA(isA<CanonBleWakeupException>()),
      );
      expect(emptyPassDriver.phase, CanonBleWakeupPhase.failed);
    });

    test('handles timeout, error notification, and stopped notification',
        () async {
      final timeoutDriver = CanonBleWakeupDriver(
        performHandshake: false,
        statusTimeout: const Duration(milliseconds: 30),
        enableNotifications: (_, __) async {},
        writeCharacteristic: (_, __, ___) async {},
        waitForStatusNotification: (_, __, ___) =>
            Completer<Uint8List>().future,
        readCharacteristic: (_, __) async => Uint8List(0),
      );

      await expectLater(
        timeoutDriver.wakeup(),
        throwsA(
          allOf(
            isA<CanonBleWakeupTimeoutException>(),
            isA<TimeoutException>(),
          ),
        ),
      );
      expect(timeoutDriver.phase, CanonBleWakeupPhase.failed);

      final errorDriver = CanonBleWakeupDriver(
        performHandshake: false,
        enableNotifications: (_, __) async {},
        writeCharacteristic: (_, __, ___) async {},
        waitForStatusNotification: (_, __, ___) async =>
            Uint8List.fromList(<int>[0xFF]),
        readCharacteristic: (_, __) async => Uint8List(0),
      );
      await expectLater(
        errorDriver.wakeup(),
        throwsA(
          isA<CanonBleWakeupException>()
              .having((e) => e.status?.isError, 'isError', isTrue),
        ),
      );

      final stoppedDriver = CanonBleWakeupDriver(
        performHandshake: false,
        enableNotifications: (_, __) async {},
        writeCharacteristic: (_, __, ___) async {},
        waitForStatusNotification: (_, __, ___) async =>
            Uint8List.fromList(<int>[0x00]),
        readCharacteristic: (_, __) async => Uint8List(0),
      );
      await expectLater(
        stoppedDriver.wakeup(),
        throwsA(
          isA<CanonBleWakeupException>()
              .having((e) => e.status?.isStopped, 'isStopped', isTrue),
        ),
      );
    });
  });

  group('SonyBleUuids, SonyBleAdvInfo & SonyBleCredentialParser', () {
    test('exposes verified Sony BLE company ID and CC00/CC02/CC06/CC07 UUIDs',
        () {
      expect(SonyBleUuids.companyId, 0x012D);
      expect(
        SonyBleUuids.cameraControlService,
        '8000cc00-cc00-ffff-ffff-ffffffffffff',
      );
      expect(
        SonyBleUuids.cameraControlCharacteristic,
        '8000cc02-cc00-ffff-ffff-ffffffffffff',
      );
      expect(
        SonyBleUuids.wifiSsidCharacteristic,
        '8000cc06-cc00-ffff-ffff-ffffffffffff',
      );
      expect(
        SonyBleUuids.wifiPasswordCharacteristic,
        '8000cc07-cc00-ffff-ffff-ffffffffffff',
      );
    });

    test('parses Sony camera 0x012D packet with 6-byte header and Tag 0x21', () {
      final bytes = Uint8List.fromList(<int>[
        0x03, 0x00, // Sony Camera device type
        0x65, 0x00, // Protocol version 0x0065
        0x5B, 0x2F, // Model code 0x2F5B
        0x21, 0x02, 0xF0, 0x00, // Tag 0x21 len 2: all 4 feature bits set
        0x22, 0x02, 0x01, 0x00, // Additional Tag 0x22
      ]);

      final info = SonyBleAdvInfo.tryParseManufacturerData(bytes);
      expect(info, isNotNull);
      expect(info!.isCamera, isTrue);
      expect(info.protocolVersion, 0x0065);
      expect(info.modelCode, 0x2F5B);
      expect(info.hasTag21, isTrue);
      expect(info.tag21Bytes, equals(<int>[0xF0, 0x00]));
      expect(info.wirelessPowerOnEnabled, isTrue);
      expect(info.remoteControlSupported, isTrue);
      expect(info.wifiHandoverSupported, isTrue);
      expect(info.wifiHandoverEnabled, isTrue);
      expect(info.tags[0x22], equals(<int>[0x01, 0x00]));
    });

    test('extracts individual Tag 0x21 feature bits and compact TLV layout', () {
      // 0xD4 = 0b1101_0100 -> powerOn(0x80), remote(0x40), handoverEnabled(0x10),
      // NOT handoverSupported(0x20)
      final partialFlags = SonyBleAdvInfo.tryParseManufacturerData(
        Uint8List.fromList(<int>[
          0x03, 0x00,
          0x65, 0x00,
          0x2C, 0x2E,
          0x21, 0x02, 0xD4, 0x00,
        ]),
      );
      expect(partialFlags, isNotNull);
      expect(partialFlags!.wirelessPowerOnEnabled, isTrue);
      expect(partialFlags.remoteControlSupported, isTrue);
      expect(partialFlags.wifiHandoverSupported, isFalse);
      expect(partialFlags.wifiHandoverEnabled, isTrue);

      // Compact TLV immediately following [0x03, 0x00]
      final compact = SonyBleAdvInfo.tryParseManufacturerData(
        Uint8List.fromList(<int>[0x03, 0x00, 0x21, 0x01, 0xA0]),
      );
      expect(compact, isNotNull);
      expect(compact!.hasTag21, isTrue);
      expect(compact.tag21Bytes, equals(<int>[0xA0]));
      expect(compact.wirelessPowerOnEnabled, isTrue);
      expect(compact.remoteControlSupported, isFalse);
      expect(compact.wifiHandoverSupported, isTrue);
      expect(compact.wifiHandoverEnabled, isFalse);

      // Supports CoreBluetooth raw payload including LE 0x012D company ID
      final withCompanyId = SonyBleAdvInfo.tryParseManufacturerData(
        Uint8List.fromList(
          <int>[0x2D, 0x01, 0x03, 0x00, 0x21, 0x02, 0x30, 0x00],
        ),
        includesCompanyId: true,
      );
      expect(withCompanyId, isNotNull);
      expect(withCompanyId!.wirelessPowerOnEnabled, isFalse);
      expect(withCompanyId.remoteControlSupported, isFalse);
      expect(withCompanyId.wifiHandoverSupported, isTrue);
      expect(withCompanyId.wifiHandoverEnabled, isTrue);
    });

    test('handles camera header without Tag 0x21', () {
      final info = SonyBleAdvInfo.tryParseManufacturerData(
        Uint8List.fromList(<int>[0x03, 0x00, 0x65, 0x00, 0x2C, 0x2E]),
      );
      expect(info, isNotNull);
      expect(info!.hasTag21, isFalse);
      expect(info.tag21Bytes, isNull);
      expect(info.wirelessPowerOnEnabled, isFalse);
      expect(info.remoteControlSupported, isFalse);
      expect(info.wifiHandoverSupported, isFalse);
      expect(info.wifiHandoverEnabled, isFalse);
    });

    test('rejects non-camera Sony 0x012D devices (WH-1000XM headphones, TVs)',
        () {
      // WH-1000XM4 / XM5 / audio devices (e.g. 0x04 0x00 / 0x02 0x00)
      expect(
        SonyBleAdvInfo.tryParseManufacturerData(
          Uint8List.fromList(<int>[0x04, 0x00, 0x21, 0x02, 0xF0, 0x00]),
        ),
        isNull,
      );
      expect(
        SonyBleAdvInfo.tryParseManufacturerData(
          Uint8List.fromList(<int>[0x02, 0x00, 0x01, 0x02, 0x03, 0x04]),
        ),
        isNull,
      );
      // Sony BRAVIA TV
      expect(
        SonyBleAdvInfo.tryParseManufacturerData(
          Uint8List.fromList(<int>[0x01, 0x00, 0x65, 0x00, 0x10, 0x20]),
        ),
        isNull,
      );
      // Wrong second byte or truncated / wrong company ID
      expect(
        SonyBleAdvInfo.tryParseManufacturerData(
          Uint8List.fromList(<int>[0x03, 0x01, 0x21, 0x02, 0xF0, 0x00]),
        ),
        isNull,
      );
      expect(
        SonyBleAdvInfo.tryParseManufacturerData(Uint8List.fromList(<int>[0x03])),
        isNull,
      );
      expect(SonyBleAdvInfo.tryParseManufacturerData(Uint8List(0)), isNull);
      expect(
        SonyBleAdvInfo.tryParseManufacturerData(
          Uint8List.fromList(<int>[0x99, 0x03, 0x03, 0x00]),
          includesCompanyId: true,
        ),
        isNull,
      );
    });

    test('SonyBleCredentialParser parses CC06/CC07 and rejects missing/empty',
        () {
      final creds = SonyBleCredentialParser.tryParse(
        ssidBytes: Uint8List.fromList(utf8.encode('DIRECT-xYz1:ILCE-7RM5\x00\x00')),
        passwordBytes: Uint8List.fromList(<int>[
          ...utf8.encode('AbCd1234\r\n'),
          0x00,
          0xAA,
        ]),
      );
      expect(creds, isNotNull);
      expect(creds!.ssid, 'DIRECT-xYz1:ILCE-7RM5');
      expect(creds.passphrase, 'AbCd1234');

      expect(
        SonyBleCredentialParser.tryParse(
          ssidBytes: null,
          passwordBytes: Uint8List.fromList(utf8.encode('AbCd1234')),
        ),
        isNull,
      );
      expect(
        SonyBleCredentialParser.tryParse(
          ssidBytes: Uint8List.fromList(utf8.encode('DIRECT-xYz1:ILCE-7RM5')),
          passwordBytes: null,
        ),
        isNull,
      );
      expect(
        SonyBleCredentialParser.tryParse(
          ssidBytes: Uint8List.fromList(<int>[0x00, 0x00]),
          passwordBytes: Uint8List.fromList(utf8.encode('AbCd1234')),
        ),
        isNull,
      );
      expect(
        SonyBleCredentialParser.tryParse(
          ssidBytes: Uint8List.fromList(utf8.encode('DIRECT-xYz1:ILCE-7RM5')),
          passwordBytes: Uint8List.fromList(<int>[0x0A, 0x0D]),
        ),
        isNull,
      );
    });
  });
}
