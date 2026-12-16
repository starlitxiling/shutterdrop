import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:camera_core/io.dart';
import 'package:test/test.dart';

void main() {
  group('PtpBuffer 64-bit & packet codecs', () {
    test('writeUint64 and readUint64 remain dart2js-safe across 64-bit range', () {
      const values = [
        0,
        1,
        0xFFFFFFFF,
        0x100000000,
        64 * 1024 * 1024 * 1024,
        0x001FFFFFFFFFFFFF,
      ];
      final w = PtpWriter();
      for (final v in values) {
        w.writeUint64(v);
      }
      final bytes = w.toBytes();
      final r = PtpReader(bytes);
      for (final expected in values) {
        expect(r.readUint64(), expected);
      }
    });

    test('PtpIpPacket InitCommandRequest and StartDataPacket roundtrip', () {
      final guid = Uint8List.fromList(List<int>.generate(16, (i) => i + 1));
      final initPkt = InitCommandRequestPacket(
        guid: guid,
        hostName: 'ShutterDrop',
      );
      final decodedInit = PtpIpPacket.decode(initPkt.encode())
          as InitCommandRequestPacket;
      expect(decodedInit.hostName, 'ShutterDrop');
      expect(decodedInit.guid, guid);

      const bigLen = 6 * 1024 * 1024 * 1024;
      final startPkt = StartDataPacket(
        transactionId: 42,
        totalDataLength: bigLen,
      );
      final decodedStart =
          PtpIpPacket.decode(startPkt.encode()) as StartDataPacket;
      expect(decodedStart.transactionId, 42);
      expect(decodedStart.totalDataLength, bigLen);
    });
  });

  group('ExifParser & RawPreviewExtractor across 5 brands', () {
    test('extracts EXIF from generated JPEG APP1 segment', () {
      final exif = CameraExifInfo(
        make: 'HASSELBLAD',
        model: 'X2D 100C',
        lensModel: 'XCD 55V f/2.5',
        focalLength: '55mm',
        aperture: 'f/2.5',
        shutterSpeed: '1/1000s',
        iso: 64,
        dateTaken: DateTime(2026, 11, 30, 14, 15, 20),
      );
      final jpeg = JpegFixtureGenerator.generateSceneJpeg(
        seed: 7,
        width: 240,
        height: 160,
        exif: exif,
      );
      final extracted = RawPreviewExtractor.extract(jpeg, filename: 'B0001.JPG');
      expect(extracted, isNotNull);
      expect(extracted!.exif?.make, 'HASSELBLAD');
      expect(extracted.exif?.model, 'X2D 100C');
      expect(extracted.exif?.lensModel, 'XCD 55V f/2.5');
      expect(extracted.exif?.focalLength, '55mm');
      expect(extracted.exif?.aperture, 'f/2.5');
      expect(extracted.exif?.shutterSpeed, '1/1000s');
      expect(extracted.exif?.iso, 64);
    });

    test('extracts embedded JPEG & EXIF from .3FR, .ARW, .NEF, .CR3, .RAF', () {
      final cases = <({String filename, Uint8List bytes, String expectedModel})>[
        (
          filename: 'B000101.3FR',
          expectedModel: 'X2D 100C',
          bytes: JpegFixtureGenerator.generateTiffRawFixture(
            seed: 1,
            totalBytes: 48 * 1024,
            exif: const CameraExifInfo(
              make: 'HASSELBLAD',
              model: 'X2D 100C',
              lensModel: 'XCD 55V f/2.5',
              focalLength: '55mm',
              aperture: 'f/2.5',
              shutterSpeed: '1/800s',
              iso: 64,
            ),
          ),
        ),
        (
          filename: 'DSC08812.ARW',
          expectedModel: 'ILCE-7RM5',
          bytes: JpegFixtureGenerator.generateTiffRawFixture(
            seed: 2,
            totalBytes: 48 * 1024,
            exif: const CameraExifInfo(
              make: 'SONY',
              model: 'ILCE-7RM5',
              lensModel: 'FE 35mm F1.4 GM',
              focalLength: '35mm',
              aperture: 'f/1.4',
              shutterSpeed: '1/1600s',
              iso: 100,
            ),
          ),
        ),
        (
          filename: 'DSC_0411.NEF',
          expectedModel: 'NIKON Z 5',
          bytes: JpegFixtureGenerator.generateNefFixture(
            seed: 3,
            totalBytes: 48 * 1024,
            exif: const CameraExifInfo(
              make: 'NIKON CORPORATION',
              model: 'NIKON Z 5',
              lensModel: 'NIKKOR Z 24-70mm f/4 S',
              focalLength: '50mm',
              aperture: 'f/4',
              shutterSpeed: '1/500s',
              iso: 200,
            ),
          ),
        ),
        (
          filename: 'IMG_2091.CR3',
          expectedModel: 'Canon EOS R5',
          bytes: JpegFixtureGenerator.generateCr3Fixture(
            seed: 4,
            totalBytes: 48 * 1024,
            exif: const CameraExifInfo(
              make: 'Canon',
              model: 'Canon EOS R5',
              lensModel: 'RF 50mm F1.2L USM',
              focalLength: '50mm',
              aperture: 'f/1.2',
              shutterSpeed: '1/2000s',
              iso: 100,
            ),
          ),
        ),
        (
          filename: 'DSCF3104.RAF',
          expectedModel: 'X-T5',
          bytes: JpegFixtureGenerator.generateRafFixture(
            seed: 5,
            totalBytes: 48 * 1024,
            exif: const CameraExifInfo(
              make: 'FUJIFILM',
              model: 'X-T5',
              lensModel: 'XF 23mm F1.4 R LM WR',
              focalLength: '23mm',
              aperture: 'f/1.4',
              shutterSpeed: '1/1000s',
              iso: 160,
            ),
          ),
        ),
      ];

      for (final c in cases) {
        final res = RawPreviewExtractor.extract(c.bytes, filename: c.filename);
        expect(res, isNotNull, reason: 'Failed extracting ${c.filename}');
        expect(res!.jpegBytes.sublist(0, 2), [0xFF, 0xD8]);
        expect(res.jpegBytes.sublist(res.jpegBytes.length - 2), [0xFF, 0xD9]);
        expect(res.exif?.model, c.expectedModel);
      }
    });
  });

  group('CubeLut 3D/1D parser, trilinear interpolation & RGBA transform', () {
    test('respects Adobe R-fastest axis order and trilinear midpoint', () {
      // 2x2x2 3D LUT with R fastest, G second, B slowest.
      // Pure red vertex (r=1, g=0, b=0) swaps to warm amber (0.8, 0.2, 0.0).
      const cubeText = '''
TITLE "Axis Test"
LUT_3D_SIZE 2
DOMAIN_MIN 0.0 0.0 0.0
DOMAIN_MAX 1.0 1.0 1.0
0.0 0.0 0.0
0.8 0.2 0.0
0.0 1.0 0.0
1.0 1.0 0.0
0.0 0.0 1.0
0.8 0.2 1.0
0.0 1.0 1.0
1.0 1.0 1.0
''';
      final lut = CubeLut.parse(cubeText);
      expect(lut.title, 'Axis Test');
      expect(lut.size, 2);
      expect(lut.is3d, isTrue);

      final (rr, rg, rb) = lut.sample(1.0, 0.0, 0.0);
      expect(rr, closeTo(0.8, 1e-4));
      expect(rg, closeTo(0.2, 1e-4));
      expect(rb, closeTo(0.0, 1e-4));

      final (br, bg, bb) = lut.sample(0.0, 0.0, 1.0);
      expect(br, closeTo(0.0, 1e-4));
      expect(bg, closeTo(0.0, 1e-4));
      expect(bb, closeTo(1.0, 1e-4));

      // Midpoint between (0,0,0) and (1,0,0) -> (0.4, 0.1, 0.0).
      final (mr, mg, mb) = lut.sample(0.5, 0.0, 0.0);
      expect(mr, closeTo(0.4, 1e-4));
      expect(mg, closeTo(0.1, 1e-4));
      expect(mb, closeTo(0.0, 1e-4));

      // Intensity blending and alpha preservation.
      final rgba = Uint8List.fromList([255, 0, 0, 128]);
      lut.applyToRgbaInPlace(rgba, intensity: 0.5);
      // 50% between orig (255,0,0) and sampled (204,51,0) => (~230, ~26, 0, alpha=128)
      expect(rgba[0], closeTo(230, 2));
      expect(rgba[1], closeTo(26, 2));
      expect(rgba[2], 0);
      expect(rgba[3], 128);
    });

    test('parses 1D LUT, roundtrips analytical 3D sample, and rejects malformed files', () {
      const lut1d = '''
LUT_1D_SIZE 3
0.0 0.0 0.0
0.6 0.5 0.4
1.0 1.0 1.0
''';
      final parsed1d = CubeLut.parse(lut1d, fallbackTitle: 'My 1D');
      expect(parsed1d.is3d, isFalse);
      expect(parsed1d.title, 'My 1D');
      final (r, g, b) = parsed1d.sample(0.5, 0.5, 0.5);
      expect(r, closeTo(0.6, 1e-4));
      expect(g, closeTo(0.5, 1e-4));
      expect(b, closeTo(0.4, 1e-4));

      final sampleCube = BuiltInFilterPresets.sampleTokyoCubeText();
      final reparsed = CubeLut.parse(sampleCube);
      expect(reparsed.size, 9);
      expect(reparsed.toCubeText(), contains('LUT_3D_SIZE 9'));

      expect(
        () => CubeLut.parse('TITLE "Broken"\nLUT_3D_SIZE 3\n0 0 0\n'),
        throwsFormatException,
      );
    });
  });

  group('QrCodeMatrix & GuestDropHtmlBuilder', () {
    test('encodes short, LAN, and version-7+ payloads with valid finder & timing modules', () {
      for (final url in [
        'http://192.168.1.5:8788/drop/ab12',
        'http://172.20.10.1:8788/drop/9f3c7d?source=lan&mode=instant',
        'https://drop.shutterdrop.example.com/drop/token-0123456789abcdef-ghijklmnop-qrstuvwxyz-0123456789abcdef?from=sony-a7rv&album=street',
      ]) {
        final qr = QrCodeMatrix.encode(url);
        expect(qr.size, qr.version * 4 + 17);
        expect(qr.modules.length, qr.size * qr.size);

        // Top-left 7x7 finder corners + center must be dark, (7,0..7) separator light.
        expect(qr.isDark(0, 0), isTrue);
        expect(qr.isDark(6, 0), isTrue);
        expect(qr.isDark(0, 6), isTrue);
        expect(qr.isDark(3, 3), isTrue);
        expect(qr.isDark(7, 7), isFalse);

        // Top-right and bottom-left finders.
        expect(qr.isDark(qr.size - 1, 0), isTrue);
        expect(qr.isDark(qr.size - 4, 3), isTrue);
        expect(qr.isDark(0, qr.size - 1), isTrue);
        expect(qr.isDark(3, qr.size - 4), isTrue);

        // Dark module always at (8, 4 * version + 9).
        expect(qr.isDark(8, 4 * qr.version + 9), isTrue);

        // Deterministic output.
        final qr2 = QrCodeMatrix.encode(url);
        expect(qr2.modules, qr.modules);
      }

      expect(
        QrCodeMatrix.buildWifiPayload(
          ssid: 'Xiling:Hotspot;1',
          password: r'pass\word',
        ),
        r'WIFI:T:WPA;S:Xiling\:Hotspot\;1;P:pass\\word;;',
      );
    });

    test('builds escaped H5 pickup page with optional PhotographerCard', () {
      final photos = [
        GuestDropPhoto(
          id: 'p1',
          filename: 'B000101<script>.png',
          mimeType: 'image/png',
          bytes: Uint8List.fromList([1, 2, 3, 4]),
          cameraModel: 'X2D 100C',
          exposureSummary: '55mm f/2.5 1/1000s',
          filterName: 'Tokyo Neon 3D',
        ),
      ];

      final withoutCard = GuestDropHtmlBuilder.buildPickupPageHtml(
        token: 'tk99',
        photos: photos,
        expiresAt: DateTime(2026, 11, 30, 18, 30),
        photographerCard: const PhotographerCard(enabled: false, displayName: 'Hidden'),
      );
      expect(withoutCard, isNot(contains('<script>.png')));
      expect(withoutCard, contains('B000101&lt;script&gt;.png'));
      expect(withoutCard, contains('/drop/tk99/file/p1?dl=1'));
      expect(withoutCard, isNot(contains('摄影师名片')));

      final withCard = GuestDropHtmlBuilder.buildPickupPageHtml(
        token: 'tk99',
        photos: photos,
        expiresAt: DateTime(2026, 11, 30, 18, 30),
        photographerCard: const PhotographerCard(
          enabled: true,
          displayName: '林夕摄影',
          platform: '小红书',
          handle: '@linxi_photo',
          bio: '扫街人像随缘互勉',
        ),
      );
      expect(withCard, contains('摄影师名片 · 小红书'));
      expect(withCard, contains('@linxi_photo'));
    });
  });

  group('Nikon .NP3 Flexible Color & Nature by Links recipe', () {
    test('encodes, parses binary .NP3, and compiles into responsive 3D LUT', () {
      final np3Bytes = BuiltInFilterPresets.sampleNatureByLinksNp3Bytes();
      expect(NikonNp3Parser.looksLikeNp3(np3Bytes, filename: 'Nature_by_Links.NP3'), isTrue);

      final parsed = NikonNp3Parser.parse(np3Bytes, fallbackName: 'Fallback');
      expect(parsed.name, 'Nature by Links');
      expect(parsed.saturation, 10);
      expect(parsed.contrast, 12);
      expect(parsed.colorBlender['green']?.chroma, 18);
      expect(parsed.highlightsWheel.hueDegrees, closeTo(42.0, 1.0));

      final lut = parsed.compileToCubeLut(size: 11);
      expect(lut.is3d, isTrue);
      expect(lut.size, 11);

      // Foliage green (0.2, 0.65, 0.2) should look more luminous/emerald than raw input
      final (gr, gg, gb) = lut.sample(0.2, 0.65, 0.2);
      expect(gg, greaterThan(gr));
      expect(gg, greaterThan(0.65));
    });

    test('BuiltInFilterPresets exposes Nature by Links & Nikon Cloud presets', () {
      final links = BuiltInFilterPresets.all.firstWhere(
        (p) => p.id == 'nature_by_links',
      );
      expect(links.name, 'Nature by Links');
      expect(links.category, '尼康云创');
      expect(links.sourceBrand, CameraBrand.nikon);
      expect(links.lut, isNotNull);
      expect(links.lut!.is3d, isTrue);

      for (final brand in [
        CameraBrand.hasselblad,
        CameraBrand.fujifilm,
        CameraBrand.sony,
        CameraBrand.nikon,
        CameraBrand.canon,
      ]) {
        expect(
          BuiltInFilterPresets.all.any((p) => p.sourceBrand == brand),
          isTrue,
          reason: 'Expected built-in recipe for $brand',
        );
      }

      // Lazy caching returns identical CubeLut instance without startup bloat
      expect(identical(links.lut, links.lut), isTrue);

      final mastersLandscape = BuiltInFilterPresets.all
          .where((p) => p.category == '大师·拍景')
          .toList();
      final mastersPortrait = BuiltInFilterPresets.all
          .where((p) => p.category == '大师·拍人')
          .toList();
      expect(mastersLandscape.length, greaterThanOrEqualTo(4));
      expect(mastersPortrait.length, greaterThanOrEqualTo(5));
      expect(mastersPortrait.first.lut, isNotNull);
    });

    test('CrossBrandColorProfile neutralizes source cast & XmpPresetParser parses Lightroom .xmp', () {
      expect(
        CrossBrandColorProfile.neutralizationMatrix(
          sourceBrand: CameraBrand.nikon,
          targetBrand: CameraBrand.nikon,
        ),
        isNull,
      );
      final cross = CrossBrandColorProfile.neutralizationMatrix(
        sourceBrand: CameraBrand.nikon,
        targetBrand: CameraBrand.fujifilm,
      );
      expect(cross, isNotNull);
      final rgba = Uint8List.fromList([200, 180, 140, 222]);
      CrossBrandColorProfile.applyMatrixToRgbaInPlace(rgba, cross!);
      expect(rgba[3], 222);

      final xmp = XmpPresetParser.sampleCanonPortraitXmpText();
      final recipe = XmpPresetParser.parse(xmp);
      expect(recipe.name, 'Canon 日系粉嫩人像');
      expect(recipe.colorBlender['orange']?.brightness, 18);
      final lut = recipe.compileToCubeLut(size: 9);
      expect(lut.is3d, isTrue);

      for (final b in [
        CameraBrand.nikon,
        CameraBrand.sony,
        CameraBrand.canon,
        CameraBrand.fujifilm,
        CameraBrand.hasselblad,
      ]) {
        final profile = PowerOffWakeupCatalog.forBrand(b);
        expect(profile.cameraMenuPath, isNotEmpty);
        expect(profile.speedNote, isNotEmpty);
        expect(profile.wakeupCharacteristicUuid, isNotEmpty);
      }
    });
  });

  group('PowerOffWakeupCatalog & CameraWifiQrParser', () {
    test('all 5 brands populate BLE wakeup payloads, SSID prefixes, gateways & evidence notes', () {
      expect(PowerOffWakeupCatalog.all.length, 5);
      for (final profile in PowerOffWakeupCatalog.all) {
        expect(profile.wifiSsidPrefixes, isNotEmpty,
            reason: '${profile.brand} must have wifiSsidPrefixes');
        expect(profile.wakeupPayloadBytes, isNotEmpty,
            reason: '${profile.brand} must have wakeupPayloadBytes');
        expect(profile.sleepPayloadBytes, isNotEmpty,
            reason: '${profile.brand} must have sleepPayloadBytes');
        expect(profile.defaultGatewayHost, matches(RegExp(r'^\d+\.\d+\.\d+\.\d+$')),
            reason: '${profile.brand} must have IPv4 defaultGatewayHost');
        expect(profile.protocolEvidenceNote, isNotEmpty,
            reason: '${profile.brand} must document protocol evidence');
        expect(profile.wakeupCharacteristicUuid.length, greaterThanOrEqualTo(8));
      }

      expect(PowerOffWakeupCatalog.nikon.bleServiceUuid,
          '0000DE00-3DD4-4255-8D62-6DC7B9BD5561');
      expect(PowerOffWakeupCatalog.nikon.wakeupCharacteristicUuid,
          '00002005-3DD4-4255-8D62-6DC7B9BD5561');
      expect(PowerOffWakeupCatalog.nikon.defaultGatewayHost, '192.168.1.1');
      expect(PowerOffWakeupCatalog.nikon.isVerifiedHardwareProtocol, isTrue);
      expect(PowerOffWakeupCatalog.nikon.wifiCredentialCharacteristicUuid,
          '00002004-3DD4-4255-8D62-6DC7B9BD5561');

      expect(PowerOffWakeupCatalog.sony.bleServiceUuid,
          '8000CC00-CC00-FFFF-FFFF-FFFFFFFFFFFF');
      expect(PowerOffWakeupCatalog.sony.wakeupCharacteristicUuid,
          '8000CC02-CC00-FFFF-FFFF-FFFFFFFFFFFF');
      expect(PowerOffWakeupCatalog.sony.wifiCredentialCharacteristicUuid,
          '8000CC06-CC00-FFFF-FFFF-FFFFFFFFFFFF');
      expect(PowerOffWakeupCatalog.sony.defaultGatewayHost, '192.168.122.1');
      expect(PowerOffWakeupCatalog.sony.isVerifiedHardwareProtocol, isFalse);

      expect(PowerOffWakeupCatalog.canon.bleServiceUuid,
          '00020000-0000-1000-0000-D8492FFFA821');
      expect(PowerOffWakeupCatalog.canon.wakeupCharacteristicUuid,
          '00020002-0000-1000-0000-D8492FFFA821');
      expect(PowerOffWakeupCatalog.canon.wifiCredentialCharacteristicUuid,
          '00020004-0000-1000-0000-D8492FFFA821');
      expect(PowerOffWakeupCatalog.canon.defaultGatewayHost, '192.168.1.2');
      expect(PowerOffWakeupCatalog.canon.isVerifiedHardwareProtocol, isTrue);

      expect(PowerOffWakeupCatalog.fujifilm.defaultGatewayHost, '192.168.0.1');
      expect(PowerOffWakeupCatalog.fujifilm.isVerifiedHardwareProtocol, isFalse);

      expect(PowerOffWakeupCatalog.hasselblad.defaultGatewayHost, '192.168.2.1');
      expect(PowerOffWakeupCatalog.hasselblad.isVerifiedHardwareProtocol, isFalse);

      // Backwards-compatible constructor defaults
      const minimal = BrandPowerOffProfile(
        brand: CameraBrand.generic,
        supportsPowerOffTransfer: false,
        featureName: 'Test',
        cameraMenuPath: 'Menu',
        bleServiceUuid: '00001800-0000-1000-8000-00805F9B34FB',
        wakeupCharacteristicUuid: '00002A00-0000-1000-8000-00805F9B34FB',
        highSpeedProtocolLabel: 'PTP/IP',
        speedNote: 'Note',
        batteryNote: 'Battery',
      );
      expect(minimal.defaultGatewayHost, '192.168.1.1');
      expect(minimal.wifiSsidPrefixes, isEmpty);
      expect(minimal.wakeupPayloadBytes, isEmpty);
      expect(minimal.sleepPayloadBytes, isEmpty);
      expect(minimal.wifiCredentialCharacteristicUuid, isNull);
      expect(minimal.isVerifiedHardwareProtocol, isFalse);
      expect(minimal.protocolEvidenceNote, isEmpty);
    });

    test('parses standard WIFI QR in any field order and handles escaped characters', () {
      final standard = CameraWifiQrParser.parse(
        'WIFI:S:Nikon_Z8_4201;T:WPA;P:NIKON1234;;',
      );
      expect(standard, isNotNull);
      expect(standard!.ssid, 'Nikon_Z8_4201');
      expect(standard.passphrase, 'NIKON1234');
      expect(standard.brandHint, CameraBrand.nikon);
      expect(standard.hostHint, '192.168.1.1');

      final reordered = CameraWifiQrParser.parse(
        'WIFI:T:WPA2;P:canonPass99;S:EOSR5-5GHz;H:false;;',
      );
      expect(reordered, isNotNull);
      expect(reordered!.ssid, 'EOSR5-5GHz');
      expect(reordered.passphrase, 'canonPass99');
      expect(reordered.brandHint, CameraBrand.canon);
      expect(reordered.hostHint, '192.168.1.2');

      final escaped = CameraWifiQrParser.parse(
        r'WIFI:T:WPA;S:Xiling\:Hotspot\;1;P:pass\\word\;2\:3;;',
      );
      expect(escaped, isNotNull);
      expect(escaped!.ssid, 'Xiling:Hotspot;1');
      expect(escaped.passphrase, r'pass\word;2:3');
      expect(escaped.brandHint, isNull);

      // Trailing escaped backslash right before delimiter
      final trailingSlash = CameraWifiQrParser.parse(
        r'WIFI:S:Nikon_Z5\\;P:abc\\;;',
      );
      expect(trailingSlash, isNotNull);
      expect(trailingSlash!.ssid, r'Nikon_Z5\');
      expect(trailingSlash.passphrase, r'abc\');
      expect(trailingSlash.brandHint, CameraBrand.nikon);

      // Roundtrip with QrCodeMatrix.buildWifiPayload
      final generated = QrCodeMatrix.buildWifiPayload(
        ssid: 'FUJIFILM-X-T5:Studio;A',
        password: r'fuji\pass;1:2',
      );
      final roundtrip = CameraWifiQrParser.parse(generated);
      expect(roundtrip, isNotNull);
      expect(roundtrip!.ssid, 'FUJIFILM-X-T5:Studio;A');
      expect(roundtrip.passphrase, r'fuji\pass;1:2');
      expect(roundtrip.brandHint, CameraBrand.fujifilm);
      expect(roundtrip.hostHint, '192.168.0.1');
    });

    test('parses Sony W01 QR codes and WIFI DIRECT- QR codes', () {
      final w01Suffix = CameraWifiQrParser.parse(
        'W01:S:mRE1;P:ft67rvUx;C:ILCE-6400;M:707414B1EFA7;',
      );
      expect(w01Suffix, isNotNull);
      expect(w01Suffix!.ssid, 'DIRECT-mRE1:ILCE-6400');
      expect(w01Suffix.passphrase, 'ft67rvUx');
      expect(w01Suffix.brandHint, CameraBrand.sony);
      expect(w01Suffix.hostHint, '192.168.122.1');

      final w01Full = CameraWifiQrParser.parse(
        'W01:S:DIRECT-a1B2:ILCE-7RM5;P:87654321;C:ILCE-7RM5;;',
      );
      expect(w01Full, isNotNull);
      expect(w01Full!.ssid, 'DIRECT-a1B2:ILCE-7RM5');
      expect(w01Full.passphrase, '87654321');
      expect(w01Full.brandHint, CameraBrand.sony);
      expect(w01Full.hostHint, '192.168.122.1');

      final wifiDirect = CameraWifiQrParser.parse(
        'WIFI:S:DIRECT-xy99:ZV-E1;T:WPA;P:sonyPass12;;',
      );
      expect(wifiDirect, isNotNull);
      expect(wifiDirect!.ssid, 'DIRECT-xy99:ZV-E1');
      expect(wifiDirect.passphrase, 'sonyPass12');
      expect(wifiDirect.brandHint, CameraBrand.sony);
      expect(wifiDirect.hostHint, '192.168.122.1');
    });

    test('supports key-value and 2-line fallbacks plus case-insensitive brand inference', () {
      final kv = CameraWifiQrParser.parse('SSID=X2D-100C-A1;PASS=phocus2026');
      expect(kv, isNotNull);
      expect(kv!.ssid, 'X2D-100C-A1');
      expect(kv.passphrase, 'phocus2026');
      expect(kv.brandHint, CameraBrand.hasselblad);
      expect(kv.hostHint, '192.168.2.1');

      final twoLine = CameraWifiQrParser.parse('z_8_studio\nmySecretPass');
      expect(twoLine, isNotNull);
      expect(twoLine!.ssid, 'z_8_studio');
      expect(twoLine.passphrase, 'mySecretPass');
      expect(twoLine.brandHint, CameraBrand.nikon);
      expect(twoLine.hostHint, '192.168.1.1');

      // Hand-typed WiFi: key-value format with semicolon inside password
      final handTyped = CameraWifiQrParser.parse('WiFi: Nikon_Z5\n密码: abc;123');
      expect(handTyped, isNotNull);
      expect(handTyped!.ssid, 'Nikon_Z5');
      expect(handTyped.passphrase, 'abc;123');
      expect(handTyped.brandHint, CameraBrand.nikon);
      expect(handTyped.hostHint, '192.168.1.1');

      // Single-line key-value with semicolon inside password followed by HOST
      final semiPass = CameraWifiQrParser.parse(
        'SSID=Nikon_Z6II;PASS=p@ss;word!99;HOST=192.168.1.25',
      );
      expect(semiPass, isNotNull);
      expect(semiPass!.ssid, 'Nikon_Z6II');
      expect(semiPass.passphrase, 'p@ss;word!99');
      expect(semiPass.brandHint, CameraBrand.nikon);
      expect(semiPass.hostHint, '192.168.1.25');

      expect(CameraWifiQrParser.inferBrandFromSsid('nikon_z6iii_01'), CameraBrand.nikon);
      expect(CameraWifiQrParser.inferBrandFromSsid('Z_5_9921'), CameraBrand.nikon);
      expect(CameraWifiQrParser.inferBrandFromSsid('direct-ab12:ILCE-7M4'), CameraBrand.sony);
      expect(CameraWifiQrParser.inferBrandFromSsid('eos-r6m2-wifi'), CameraBrand.canon);
      expect(CameraWifiQrParser.inferBrandFromSsid('canon_5d4'), CameraBrand.canon);
      expect(CameraWifiQrParser.inferBrandFromSsid('fujifilm-gfx100s'), CameraBrand.fujifilm);
      expect(CameraWifiQrParser.inferBrandFromSsid('hasselblad_x2dii'), CameraBrand.hasselblad);
      expect(CameraWifiQrParser.inferBrandFromSsid('cfv100c_ap'), CameraBrand.hasselblad);
      expect(CameraWifiQrParser.inferBrandFromSsid('CafeGuestWiFi'), isNull);
      expect(CameraWifiQrParser.inferBrandFromSsid('   '), isNull);
    });

    test('returns null on invalid or malformed inputs', () {
      for (final invalid in [
        '',
        '   ',
        'just-a-single-line',
        'https://shutterdrop.example.com/connect',
        'WIFI:T:WPA;P:onlypass;;',
        'WIFI:S:;T:WPA;P:emptyssid;;',
        'W01:P:missingSsid;C:ILCE-7M4;',
        'line one\nline two\nline three',
      ]) {
        expect(
          CameraWifiQrParser.parse(invalid),
          isNull,
          reason: 'Expected null for invalid input: "$invalid"',
        );
      }
    });
  });

  group('PtpIpTransport deterministic GUID & eventSocket onDone', () {
    test('derives stable 16-byte deterministic GUID per clientName and honors explicit clientGuid', () {
      final t1 = PtpIpTransport(host: '192.168.1.1', clientName: 'ShutterDrop');
      final t2 = PtpIpTransport(host: '192.168.1.1', clientName: 'ShutterDrop');
      final tOther = PtpIpTransport(host: '192.168.1.1', clientName: 'NikonZ5Client');

      expect(t1.clientGuid.length, 16);
      expect(t1.clientGuid, orderedEquals(t2.clientGuid));
      expect(t1.clientGuid, isNot(orderedEquals(tOther.clientGuid)));
      expect(t1.clientGuid[6] & 0xF0, 0x50);
      expect(t1.clientGuid[8] & 0xC0, 0x80);

      final customGuid = Uint8List.fromList(List<int>.generate(16, (i) => 0xA0 + i));
      final tCustom = PtpIpTransport(
        host: '192.168.1.1',
        clientGuid: customGuid,
      );
      expect(tCustom.clientGuid, orderedEquals(customGuid));
    });

    test('fails fast with PtpException when eventSocket closes before InitEventAck', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      var socketIndex = 0;
      final serverSub = server.listen((socket) {
        final idx = socketIndex++;
        if (idx == 0) {
          socket.listen((_) {
            final ack = InitCommandAckPacket(
              connectionNumber: 7,
              cameraGuid: Uint8List(16),
              cameraName: 'NIKON Z 5',
            );
            socket.add(ack.encode());
          });
        } else {
          // Camera closes event socket immediately without InitEventAck.
          socket.destroy();
        }
      });
      addTearDown(() async {
        await serverSub.cancel();
        await server.close();
      });

      final transport = PtpIpTransport(
        host: InternetAddress.loopbackIPv4.address,
        port: server.port,
        connectTimeout: const Duration(seconds: 5),
      );
      final sw = Stopwatch()..start();
      await expectLater(
        transport.connect(),
        throwsA(isA<PtpException>()),
      );
      sw.stop();
      expect(sw.elapsedMilliseconds, lessThan(2000));
    });
  });

  group('PtpEngine GetObjectPropList resilience & MTP array/64/128-bit parsing', () {
    test('parseObjectPropList safely skips Int64, 128-bit, and MTP arrays 0x4001..0x400A', () {
      final w = PtpWriter();
      const handle = 0x00010042;
      // 11 property entries for one object handle.
      w.writeUint32(11);

      // 1) storageId (UINT32)
      w.writeUint32(handle);
      w.writeUint16(PtpObjectPropCodes.storageId);
      w.writeUint16(PtpDataTypes.uint32);
      w.writeUint32(CameraProtocolConstants.slot1StorageId);

      // 2) objectFormat (UINT16)
      w.writeUint32(handle);
      w.writeUint16(PtpObjectPropCodes.objectFormat);
      w.writeUint16(PtpDataTypes.uint16);
      w.writeUint16(PtpObjectFormats.jpeg);

      // 3) unknown Int64 prop (0x0007, 8B)
      w.writeUint32(handle);
      w.writeUint16(0xDC99);
      w.writeUint16(0x0007);
      w.writeUint32(0x11223344);
      w.writeInt32(-1);

      // 4) unknown Int128 prop (0x0009, 16B)
      w.writeUint32(handle);
      w.writeUint16(0xDC9A);
      w.writeUint16(0x0009);
      w.writeBytes(List<int>.filled(16, 0x5A));

      // 5) unknown Uint128 prop (0x000A, 16B)
      w.writeUint32(handle);
      w.writeUint16(0xDC9B);
      w.writeUint16(0x000A);
      w.writeBytes(List<int>.filled(16, 0xA5));

      // 6) AUINT8 array (0x4002): 3 elements * 1B
      w.writeUint32(handle);
      w.writeUint16(0xDC9C);
      w.writeUint16(0x4002);
      w.writeUint32(3);
      w.writeBytes([1, 2, 3]);

      // 7) AUINT16 array (0x4004): 2 elements * 2B
      w.writeUint32(handle);
      w.writeUint16(0xDC9D);
      w.writeUint16(0x4004);
      w.writeUint32(2);
      w.writeUint16(0x1234);
      w.writeUint16(0x5678);

      // 8) AUINT32 array (0x4006): 2 elements * 4B
      w.writeUint32(handle);
      w.writeUint16(0xDC9E);
      w.writeUint16(0x4006);
      w.writeUint32(2);
      w.writeUint32(10);
      w.writeUint32(20);

      // 9) AUINT128 array (0x400A): 1 element * 16B
      w.writeUint32(handle);
      w.writeUint16(0xDC9F);
      w.writeUint16(0x400A);
      w.writeUint32(1);
      w.writeBytes(List<int>.filled(16, 0xCC));

      // 10) objectCompressedSize (UINT64)
      w.writeUint32(handle);
      w.writeUint16(PtpObjectPropCodes.objectCompressedSize);
      w.writeUint16(PtpDataTypes.uint64);
      w.writeUint64(12345678);

      // 11) objectFileName (STRING) — proves cursor alignment remained exact!
      w.writeUint32(handle);
      w.writeUint16(PtpObjectPropCodes.objectFileName);
      w.writeUint16(PtpDataTypes.string);
      w.writePtpString('DSC_8002.JPG');

      final items = PtpEngine.parseObjectPropList(
        w.toBytes(),
        storageLabels: const {CameraProtocolConstants.slot1StorageId: 'SD Slot 1'},
      );
      expect(items.length, 1);
      expect(items.first.filename, 'DSC_8002.JPG');
      expect(items.first.sizeBytes, 12345678);
      expect(items.first.storageLabel, 'SD Slot 1');
    });

    test('listMediaPage falls back cleanly to getObjectInfo on non-OK or corrupted GetObjectPropList', () async {
      for (final mode in ['non_ok', 'corrupt_payload']) {
        final transport = _FakePropListFallbackTransport(mode: mode);
        final engine = PtpEngine(transport);
        await engine.connectAndOpenSession();
        final media = await engine.listMediaPage(limit: 10);
        expect(media.length, 1, reason: 'Fallback failed for mode=$mode');
        expect(media.first.filename, 'DSC_0001.NEF');
        expect(media.first.sizeBytes, 31457280);
        expect(transport.getObjectInfoCalls, 1);
      }
    });

    test('probes GetObjectPropList optimistically when omitted from DeviceInfo (Nikon Z5 V1.50) and parses width/height + GetPartialObject header', () async {
      final transport = _FakePropListFallbackTransport(mode: 'nikon_z5_unlisted_proplist');
      final engine = PtpEngine(transport);
      final info = await engine.connectAndOpenSession();
      expect(info.supportsOperation(PtpOpcodes.getObjectPropList), isFalse);

      final media = await engine.listMediaPage(limit: 10);
      expect(media.length, 1);
      expect(media.first.filename, 'DSC_2875.JPG');
      expect(media.first.width, 6016);
      expect(media.first.height, 4016);
      expect(transport.getObjectInfoCalls, 0);

      final header = await engine.getObjectHeaderBytes(0x00010001, maxBytes: 65536);
      expect(header, isNotNull);
      expect(header!.sublist(0, 4), [0xFF, 0xD8, 0xFF, 0xE1]);
    });

    test('listMediaPage skips whole-card GetObjectPropList (0x9805) when handles exceed 150', () async {
      final transport = _FakePropListFallbackTransport(
        mode: 'large_card',
        handleCount: 160,
      );
      final engine = PtpEngine(transport);
      await engine.connectAndOpenSession();

      final media = await engine.listMediaPage(limit: 10);
      expect(media.length, 10);
      expect(transport.propListCalls, 0);
      expect(transport.getObjectInfoCalls, 10);
    });

    test('listMediaPage skips 0x3001 association folder handles without returning short pages or shifting offsets', () async {
      final transport = _FakePropListFallbackTransport(
        mode: 'large_card',
        handleCount: 160,
        associationHandles: const {0x0001009E, 0x00010095, 0x00010085},
      );
      final engine = PtpEngine(transport);
      await engine.connectAndOpenSession();

      final page1 = await engine.listMediaPage(offset: 0, limit: 15);
      final page2 = await engine.listMediaPage(offset: 15, limit: 15);
      expect(page1.length, 15);
      expect(page2.length, 15);
      expect(
        page1.map((m) => m.id).toSet().intersection(page2.map((m) => m.id).toSet()),
        isEmpty,
      );
      expect(transport.getObjectHandlesCalls, 1);
    });

    test('BuiltInFilterPresets ships 45 unique presets across expanded categories', () {
      expect(BuiltInFilterPresets.all.length, 45);
      final ids = BuiltInFilterPresets.all.map((p) => p.id).toSet();
      expect(ids.length, BuiltInFilterPresets.all.length);
      expect(BuiltInFilterPresets.categories, containsAll(['理光·徕卡', '氛围电影']));
      for (final p in BuiltInFilterPresets.all) {
        if (p.recipe != null) {
          final lut = p.lut;
          expect(lut, isNotNull, reason: 'Preset ${p.id} must build a LUT');
        }
      }
    });
  });

  group('Zero-copy streaming PtpIpFrameDecoder & chronological bulk listing', () {
    test('PtpIpFrameDecoder streams >32MB single EndDataPacket incrementally with zero cap errors', () {
      final decoder = PtpIpFrameDecoder();
      const txId = 7;
      // 40 MiB single EndDataPacket (> old 32 MiB maxFrameBytes cap, e.g. Nikon Z5 MOV/NEF)
      const payloadSize = 40 * 1024 * 1024;
      const frameLen = 12 + payloadSize;

      // Feed the 12-byte EndDataPacket header split awkwardly across 5 + 7 bytes.
      final header = Uint8List(12);
      final hv = ByteData.sublistView(header);
      hv.setUint32(0, frameLen, Endian.little);
      hv.setUint32(4, PtpIpPacketType.endDataPacket, Endian.little);
      hv.setUint32(8, txId, Endian.little);

      decoder.addChunk(header.sublist(0, 5));
      expect(decoder.drainPackets(), isEmpty);
      decoder.addChunk(header.sublist(5, 12));
      expect(decoder.drainPackets(), isEmpty);

      // Stream 40 MiB payload in 1 MiB reusable chunks + trailing CmdResponse in final chunk.
      final oneMb = Uint8List(1024 * 1024);
      for (var i = 0; i < oneMb.length; i++) {
        oneMb[i] = i & 0xFF;
      }
      var receivedBytes = 0;
      var sawEndData = false;
      var sawCmdResp = false;

      for (var m = 0; m < 40; m++) {
        if (m < 39) {
          decoder.addChunk(oneMb);
        } else {
          final cmdResp = const CmdResponsePacket(
            responseCode: PtpResponseCodes.ok,
            transactionId: txId,
          ).encode();
          final tail = Uint8List(oneMb.length + cmdResp.length)
            ..setRange(0, oneMb.length, oneMb)
            ..setRange(oneMb.length, oneMb.length + cmdResp.length, cmdResp);
          decoder.addChunk(tail);
        }
        final pkts = decoder.drainPackets();
        expect(pkts, isNotEmpty);
        for (final pkt in pkts) {
          if (pkt is DataPacket) {
            expect(pkt.transactionId, txId);
            receivedBytes += pkt.payload.length;
          } else if (pkt is EndDataPacket) {
            expect(pkt.transactionId, txId);
            receivedBytes += pkt.payload.length;
            sawEndData = true;
          } else if (pkt is CmdResponsePacket) {
            expect(pkt.transactionId, txId);
            expect(pkt.responseCode, PtpResponseCodes.ok);
            sawCmdResp = true;
          }
        }
      }

      expect(receivedBytes, payloadSize);
      expect(sawEndData, isTrue);
      expect(sawCmdResp, isTrue);
    });

    test('PtpIpFrameDecoder still rejects oversized control frames and malformed data headers', () {
      final decoder = PtpIpFrameDecoder();
      final badControl = Uint8List(8);
      ByteData.sublistView(badControl)
        ..setUint32(0, PtpIpFrameDecoder.maxFrameBytes + 16, Endian.little)
        ..setUint32(4, PtpIpPacketType.cmdResponse, Endian.little);
      decoder.addChunk(badControl);
      expect(
        decoder.drainPackets,
        throwsA(isA<PtpProtocolException>()),
      );

      final decoder2 = PtpIpFrameDecoder();
      final badData = Uint8List(12);
      ByteData.sublistView(badData)
        ..setUint32(0, 10, Endian.little)
        ..setUint32(4, PtpIpPacketType.endDataPacket, Endian.little);
      decoder2.addChunk(badData);
      expect(
        decoder2.drainPackets,
        throwsA(isA<PtpProtocolException>()),
      );
    });

    test('PtpEngine.listMediaPage sorts bulk prop list newest-first by captureDate across out-of-order handles', () async {
      final w = PtpWriter();
      void addStringProp(int handle, int prop, String val) {
        w
          ..writeUint32(handle)
          ..writeUint16(prop)
          ..writeUint16(PtpDataTypes.string)
          ..writePtpString(val);
      }

      void addUint32Prop(int handle, int prop, int val) {
        w
          ..writeUint32(handle)
          ..writeUint16(prop)
          ..writeUint16(PtpDataTypes.uint32)
          ..writeUint32(val);
      }

      void addUint16Prop(int handle, int prop, int val) {
        w
          ..writeUint32(handle)
          ..writeUint16(prop)
          ..writeUint16(PtpDataTypes.uint16)
          ..writeUint16(val);
      }

      // 3 items * 4 props = 12 elements; handles intentionally out of captureDate order
      w.writeUint32(12);
      // Handle 0x00010001 (newest date, earlier handle)
      addUint32Prop(0x00010001, PtpObjectPropCodes.storageId, 0x00010001);
      addUint16Prop(0x00010001, PtpObjectPropCodes.objectFormat, PtpObjectFormats.jpeg);
      addStringProp(0x00010001, PtpObjectPropCodes.objectFileName, 'DSC_0003.JPG');
      addStringProp(0x00010001, PtpObjectPropCodes.dateCreated, '20261212T213000');
      // Handle 0x00010002 (oldest date)
      addUint32Prop(0x00010002, PtpObjectPropCodes.storageId, 0x00020001);
      addUint16Prop(0x00010002, PtpObjectPropCodes.objectFormat, PtpObjectFormats.jpeg);
      addStringProp(0x00010002, PtpObjectPropCodes.objectFileName, 'DSC_0001.JPG');
      addStringProp(0x00010002, PtpObjectPropCodes.dateCreated, '20261212T211000');
      // Handle 0x00010003 (middle date, highest handle)
      addUint32Prop(0x00010003, PtpObjectPropCodes.storageId, 0x00020001);
      addUint16Prop(0x00010003, PtpObjectPropCodes.objectFormat, PtpObjectFormats.jpeg);
      addStringProp(0x00010003, PtpObjectPropCodes.objectFileName, 'DSC_0002.JPG');
      addStringProp(0x00010003, PtpObjectPropCodes.dateCreated, '20261212T212000');

      final propPayload = w.toBytes();
      final transport = _ChronoPropListTransport(propPayload);
      final engine = PtpEngine(transport);
      await engine.connectAndOpenSession();

      final items = await engine.listMediaPage(limit: 10, newestFirst: true);
      expect(
        items.map((e) => e.filename).toList(),
        ['DSC_0003.JPG', 'DSC_0002.JPG', 'DSC_0001.JPG'],
      );
    });

    test('PtpIpTransport answers PingPacket on both event and idle command sockets and handles CancelTransaction', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);

      Socket? serverCmd;
      Socket? serverEvent;
      final cmdPongCompleter = Completer<void>();
      final eventPongCompleter = Completer<void>();
      final cmdDecoder = PtpIpFrameDecoder();
      final eventDecoder = PtpIpFrameDecoder();
      var socketIndex = 0;

      server.listen((sock) {
        final idx = socketIndex++;
        if (idx == 0) {
          serverCmd = sock;
          sock.listen((chunk) {
            cmdDecoder.addChunk(chunk);
            for (final pkt in cmdDecoder.drainPackets()) {
              if (pkt is InitCommandRequestPacket) {
                sock.add(
                  InitCommandAckPacket(
                    connectionNumber: 42,
                    cameraGuid: Uint8List(16),
                    cameraName: 'Nikon Z 5',
                  ).encode(),
                );
              } else if (pkt is PongPacket && !cmdPongCompleter.isCompleted) {
                cmdPongCompleter.complete();
              } else if (pkt is CmdRequestPacket &&
                  pkt.opcode == PtpOpcodes.getObject) {
                sock.add(
                  CancelTransactionPacket(transactionId: pkt.transactionId)
                      .encode(),
                );
              }
            }
          });
        } else {
          serverEvent = sock;
          sock.listen((chunk) {
            eventDecoder.addChunk(chunk);
            for (final pkt in eventDecoder.drainPackets()) {
              if (pkt is InitEventRequestPacket) {
                sock.add(const InitEventAckPacket().encode());
              } else if (pkt is PongPacket && !eventPongCompleter.isCompleted) {
                eventPongCompleter.complete();
              }
            }
          });
        }
      });

      final transport = PtpIpTransport(
        host: InternetAddress.loopbackIPv4.address,
        port: server.port,
      );
      addTearDown(transport.disconnect);
      await transport.connect();

      // Send PingPacket keepalives on BOTH idle command socket and event socket
      serverCmd!.add(const PingPacket().encode());
      serverEvent!.add(const PingPacket().encode());
      await cmdPongCompleter.future.timeout(const Duration(seconds: 2));
      await eventPongCompleter.future.timeout(const Duration(seconds: 2));

      // Camera sending CancelTransaction during GetObject must fail immediately, not hang
      await expectLater(
        transport.sendCommandStreaming(
          PtpOpcodes.getObject,
          params: const [0x00010001],
          onDataChunk: (_, __) {},
          timeout: const Duration(seconds: 3),
        ),
        throwsA(
          isA<PtpException>().having(
            (e) => e.message,
            'message',
            contains('cancelled'),
          ),
        ),
      );

      // Closing event socket unexpectedly must trigger onUnexpectedDisconnect
      final dropCompleter = Completer<String>();
      transport.onUnexpectedDisconnect = (reason) {
        if (!dropCompleter.isCompleted) dropCompleter.complete(reason);
      };
      await serverEvent!.close();
      final dropReason =
          await dropCompleter.future.timeout(const Duration(seconds: 2));
      expect(dropReason, contains('event socket'));
      expect(transport.isConnected, isFalse);
    });

    test('PtpIpTransport timeout before data phase does not corrupt queue and mid-data timeout disconnects cleanly', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);

      var socketIndex = 0;
      var getStorageCalls = 0;
      var sawCancelPacket = false;
      final cmdDecoder = PtpIpFrameDecoder();
      final eventDecoder = PtpIpFrameDecoder();

      server.listen((sock) {
        final idx = socketIndex++;
        if (idx == 0) {
          sock.listen((chunk) {
            cmdDecoder.addChunk(chunk);
            for (final pkt in cmdDecoder.drainPackets()) {
              if (pkt is InitCommandRequestPacket) {
                sock.add(
                  InitCommandAckPacket(
                    connectionNumber: 77,
                    cameraGuid: Uint8List(16),
                    cameraName: 'Nikon Z 5',
                  ).encode(),
                );
              } else if (pkt is CancelTransactionPacket) {
                sawCancelPacket = true;
              } else if (pkt is CmdRequestPacket &&
                  pkt.opcode == PtpOpcodes.getStorageIds) {
                getStorageCalls++;
                if (getStorageCalls == 1) {
                  // Intentionally stall first command before any data phase!
                } else {
                  // Second command responds normally — proves mailbox wasn't corrupted by StreamIterator!
                  final payload = (PtpWriter()..writeUint32Array([0x00010001]))
                      .toBytes();
                  sock.add(
                    StartDataPacket(
                      transactionId: pkt.transactionId,
                      totalDataLength: payload.length,
                    ).encode(),
                  );
                  sock.add(
                    EndDataPacket(
                      transactionId: pkt.transactionId,
                      payload: payload,
                    ).encode(),
                  );
                  sock.add(
                    CmdResponsePacket(
                      responseCode: PtpResponseCodes.ok,
                      transactionId: pkt.transactionId,
                    ).encode(),
                  );
                }
              } else if (pkt is CmdRequestPacket &&
                  pkt.opcode == PtpOpcodes.getObject) {
                // Start data phase then stall forever -> transport MUST disconnect!
                sock.add(
                  StartDataPacket(
                    transactionId: pkt.transactionId,
                    totalDataLength: 1024 * 1024,
                  ).encode(),
                );
                sock.add(
                  DataPacket(
                    transactionId: pkt.transactionId,
                    payload: Uint8List(1024),
                  ).encode(),
                );
              }
            }
          });
        } else {
          sock.listen((chunk) {
            eventDecoder.addChunk(chunk);
            for (final pkt in eventDecoder.drainPackets()) {
              if (pkt is InitEventRequestPacket) {
                sock.add(const InitEventAckPacket().encode());
              }
            }
          });
        }
      });

      final transport = PtpIpTransport(
        host: InternetAddress.loopbackIPv4.address,
        port: server.port,
      );
      addTearDown(transport.disconnect);
      await transport.connect();

      // 1) Pre-data timeout sends CancelTransaction and keeps mailbox healthy (no StateError!)
      await expectLater(
        transport.sendCommand(
          PtpOpcodes.getStorageIds,
          timeout: const Duration(milliseconds: 600),
        ),
        throwsA(isA<TimeoutException>()),
      );
      expect(transport.isConnected, isTrue);

      // Subsequent command succeeds cleanly instead of throwing StateError("Already waiting for next")
      final okRes = await transport.sendCommand(
        PtpOpcodes.getStorageIds,
        timeout: const Duration(seconds: 2),
      );
      expect(okRes.responseCode, PtpResponseCodes.ok);
      expect(sawCancelPacket, isTrue);

      // 2) Mid-data-phase stall tears down the link cleanly to prevent framing desync
      await expectLater(
        transport.sendCommandStreaming(
          PtpOpcodes.getObject,
          params: const [0x00010001],
          onDataChunk: (_, __) {},
          timeout: const Duration(milliseconds: 600),
        ),
        throwsA(isA<TimeoutException>()),
      );
      expect(transport.isConnected, isFalse);
    });

    test('PtpEngine blocks 32-bit GetPartialObject wraparound above 4 GiB and probes 0x9803 optimistically', () async {
      final transport = _FourGbEdgeTransport();
      final engine = PtpEngine(transport);
      await engine.connectAndOpenSession();

      // Even though DeviceInfo omitted 0x9803, listMediaPage probes 64-bit size for 0xFFFFFFFF sentinel.
      final items = await engine.listMediaPage(limit: 5);
      expect(items.length, 1);
      expect(items.first.sizeBytes, 5 * 1024 * 1024 * 1024);
      expect(transport.propValue64Calls, 1);

      // Without 0x95C1 (GetPartialObject64), downloadObjectResumable MUST refuse crossing 4 GiB
      // instead of silently wrapping uint32 offset back to byte 0!
      await expectLater(
        engine.downloadObjectResumable(
          0x00010001,
          totalSize: 0x100000000 + 1024,
          startOffset: 0xFFFFF000,
          chunkSize: 1024 * 1024,
          onChunk: (_) {},
        ),
        throwsA(
          isA<PtpException>().having(
            (e) => e.responseCode,
            'responseCode',
            PtpResponseCodes.operationNotSupported,
          ),
        ),
      );
      expect(transport.partial32Calls, 0);

      // Mid-stream (> startOffset) 4 MiB chunk rejection steps down cleanly to 1 MiB.
      final received = BytesBuilder(copy: false);
      await engine.downloadObjectResumable(
        0x00010001,
        totalSize: 5 * 1024 * 1024,
        chunkSize: 4 * 1024 * 1024,
        onChunk: (c) => received.add(c),
      );
      expect(received.length, 5 * 1024 * 1024);
      expect(transport.sawMidStreamStepDownTo1MiB, isTrue);
    });

    test('PtpEngine uses Nikon 0x9431 (5-param) above 2 GiB when supported and queries 0x9421 size fallback', () async {
      final transport = _Nikon64BitEdgeTransport();
      final engine = PtpEngine(transport);
      await engine.connectAndOpenSession();
      expect(engine.supportsNikonGetPartialObjectEx, isTrue);
      expect(engine.supportsGetPartialObject64, isTrue);

      final items = await engine.listMediaPage(limit: 5);
      expect(items.length, 1);
      expect(items.first.sizeBytes, 5 * 1024 * 1024 * 1024);
      expect(transport.nikonSizeCalls, 1);

      const startAt = 0x100000000; // 4 GiB
      final out = BytesBuilder(copy: false);
      await engine.downloadObjectResumable(
        0x00010001,
        totalSize: startAt + 1024 * 1024,
        startOffset: startAt,
        chunkSize: 1024 * 1024,
        onChunk: (c) => out.add(c),
      );
      expect(out.length, 1024 * 1024);
      expect(transport.lastNikonExParams, [
        0x00010001,
        0, // offsetLo
        1, // offsetHi (1 * 4 GiB)
        1024 * 1024, // maxBytesLo
        0, // maxBytesHi
      ]);
    });
  });

  group('Multi-brand real-world RAW classification, preview & EXIF', () {
    test('classifies all native RAW formats, PTP codes, MIME types, labels & brands', () {
      const rawFiles = <String, ({String mime, String label, CameraBrand? brand})>{
        'DSC_0001.NEF': (
          mime: 'image/x-nikon-nef',
          label: 'Nikon NEF',
          brand: CameraBrand.nikon,
        ),
        'DSCN0002.NRW': (
          mime: 'image/x-nikon-nef',
          label: 'Nikon NRW',
          brand: CameraBrand.nikon,
        ),
        'DSC00003.ARW': (
          mime: 'image/x-sony-arw',
          label: 'Sony ARW',
          brand: CameraBrand.sony,
        ),
        'DSC00004.SRF': (
          mime: 'image/x-sony-srf',
          label: 'Sony SRF',
          brand: CameraBrand.sony,
        ),
        'DSC00005.SR2': (
          mime: 'image/x-sony-sr2',
          label: 'Sony SR2',
          brand: CameraBrand.sony,
        ),
        'IMG_0006.CR3': (
          mime: 'image/x-canon-cr3',
          label: 'Canon CR3',
          brand: CameraBrand.canon,
        ),
        'IMG_0007.CR2': (
          mime: 'image/x-canon-cr3',
          label: 'Canon CR2',
          brand: CameraBrand.canon,
        ),
        'CRW_0008.CRW': (
          mime: 'image/x-canon-crw',
          label: 'Canon CRW',
          brand: CameraBrand.canon,
        ),
        'DSCF0009.RAF': (
          mime: 'image/x-fuji-raf',
          label: 'Fujifilm RAF',
          brand: CameraBrand.fujifilm,
        ),
        'B0000010.3FR': (
          mime: 'image/x-hasselblad-3fr',
          label: 'Hasselblad 3FR',
          brand: CameraBrand.hasselblad,
        ),
        'B0000011.FFF': (
          mime: 'image/x-hasselblad-3fr',
          label: 'Hasselblad FFF',
          brand: CameraBrand.hasselblad,
        ),
        'L1000012.DNG': (
          mime: 'image/x-adobe-dng',
          label: 'DNG RAW',
          brand: null,
        ),
        'P1000013.RW2': (
          mime: 'image/x-panasonic-rw2',
          label: 'Lumix RW2',
          brand: null,
        ),
        'PA010014.ORF': (
          mime: 'image/x-olympus-orf',
          label: 'OM System ORF',
          brand: null,
        ),
        'IMGP0015.PEF': (
          mime: 'image/x-pentax-pef',
          label: 'Pentax PEF',
          brand: null,
        ),
        'L1000016.RWL': (
          mime: 'image/x-leica-rwl',
          label: 'Leica RWL',
          brand: null,
        ),
        'SAM_0017.SRW': (
          mime: 'image/x-samsung-srw',
          label: 'Samsung SRW',
          brand: null,
        ),
        'SDIM0018.X3F': (
          mime: 'image/x-sigma-x3f',
          label: 'Sigma X3F',
          brand: null,
        ),
        'CF000019.IIQ': (
          mime: 'image/x-phaseone-iiq',
          label: 'Phase One IIQ',
          brand: null,
        ),
        'GOPR0020.GPR': (
          mime: 'image/x-gopro-gpr',
          label: 'GoPro GPR',
          brand: null,
        ),
      };

      for (final entry in rawFiles.entries) {
        final name = entry.key;
        final spec = entry.value;
        expect(
          CameraMediaItem.classifyMediaKind(name),
          MediaKind.raw,
          reason: '$name must be MediaKind.raw',
        );
        expect(
          CameraMediaItem.mimeTypeForFilename(name, MediaKind.raw),
          spec.mime,
          reason: 'MIME mismatch for $name',
        );
        expect(
          CameraMediaItem.describeRawFormat(name),
          spec.label,
          reason: 'describeRawFormat mismatch for $name',
        );
        expect(
          CameraMediaItem.inferBrandFromRawExtension(name),
          spec.brand,
          reason: 'inferBrandFromRawExtension mismatch for $name',
        );
      }

      // Fallback label for unknown RAW extension
      expect(CameraMediaItem.describeRawFormat('IMG_9999.XYZ'), 'XYZ RAW');

      // HEIF / HIF classification & MIME
      expect(CameraMediaItem.classifyMediaKind('IMG_1001.HIF'), MediaKind.jpeg);
      expect(CameraMediaItem.classifyMediaKind('IMG_1002.HEIF'), MediaKind.jpeg);
      expect(CameraMediaItem.mimeTypeForFilename('IMG_1001.HIF'), 'image/heif');

      // PTP format codes without filename extensions
      expect(
        CameraMediaItem.classifyMediaKind('OBJ_CR3', PtpObjectFormats.cr3),
        MediaKind.raw,
      );
      expect(
        CameraMediaItem.classifyMediaKind('OBJ_DNG', PtpObjectFormats.dng),
        MediaKind.raw,
      );
      expect(
        CameraMediaItem.classifyMediaKind('OBJ_RAF', PtpObjectFormats.raf),
        MediaKind.raw,
      );
      expect(
        CameraMediaItem.classifyMediaKind('OBJ_RW2', PtpObjectFormats.rw2),
        MediaKind.raw,
      );
      expect(
        CameraMediaItem.classifyMediaKind('OBJ_TIFF', PtpObjectFormats.tiffEp),
        MediaKind.raw,
      );
      expect(
        CameraMediaItem.classifyMediaKind('OBJ_UNDEF', PtpObjectFormats.undefinedRaw),
        MediaKind.raw,
      );
      expect(
        CameraMediaItem.classifyMediaKind('OBJ_HEIF', PtpObjectFormats.heif),
        MediaKind.jpeg,
      );
      expect(PtpObjectFormats.dng, 0x3811);
      expect(PtpObjectFormats.heif, 0x3812);
      expect(PtpObjectFormats.rw2, 0xB102);

      // CameraBrand.fromManufacturerOrModel Nikon bodies + generic non-enum brands
      for (final body in [
        'NIKON Z 6',
        'Z 7II',
        'Z 9',
        'Z f',
        'Z fc',
        'D850',
        'D780',
      ]) {
        expect(
          CameraBrand.fromManufacturerOrModel(body),
          CameraBrand.nikon,
          reason: 'Expected Nikon for $body',
        );
      }
      for (final other in [
        'Panasonic DC-S5M2',
        'OM Digital Solutions OM-1',
        'LEICA Q3',
        'RICOH IMAGING PENTAX K-3 Mark III',
      ]) {
        expect(
          CameraBrand.fromManufacturerOrModel(other),
          CameraBrand.generic,
          reason: 'Expected generic for $other',
        );
      }
    });

    test('Nikon NEF with tiny IFD0 thumb + full-res SubIFD preview & embedded APP1 thumb returns full-res untruncated JPEG and EXIF', () {
      const exif = CameraExifInfo(
        make: 'NIKON CORPORATION',
        model: 'NIKON Z 8',
        lensModel: 'NIKKOR Z 50mm f/1.2 S',
        focalLength: '50mm',
        aperture: 'f/1.4',
        shutterSpeed: '1/1250s',
        iso: 100,
      );

      final tinyThumb = JpegFixtureGenerator.generateSceneJpeg(
        seed: 11,
        width: 48,
        height: 32,
      );
      final baseFullRes = JpegFixtureGenerator.generateSceneJpeg(
        seed: 12,
        width: 320,
        height: 240,
        targetMinBytes: 18000,
        exif: exif,
      );
      // Inject an internal APP1 EXIF thumbnail (0xFF 0xD8 ... 0xFF 0xD9) into the
      // full-res preview JPEG to prove segment-length-aware parsing never truncates.
      final fullResWithEmbeddedThumb = _injectApp1ThumbnailIntoJpeg(
        baseFullRes,
        tinyThumb,
      );
      expect(fullResWithEmbeddedThumb.length, greaterThan(tinyThumb.length * 4));

      final nefBytes = _buildRealisticNefWithSubIfd(
        tinyIfd0Thumb: tinyThumb,
        fullResSubIfdPreview: fullResWithEmbeddedThumb,
        exif: exif,
      );

      final extracted = RawPreviewExtractor.extract(
        nefBytes,
        filename: 'DSC_8890.NEF',
      );
      expect(extracted, isNotNull);
      expect(extracted!.jpegBytes, orderedEquals(fullResWithEmbeddedThumb));
      expect(extracted.sourceLabel, 'Nikon NEF 内嵌高清预览');
      expect(extracted.exif?.make, 'NIKON CORPORATION');
      expect(extracted.exif?.model, 'NIKON Z 8');
      expect(extracted.exif?.lensModel, 'NIKKOR Z 50mm f/1.2 S');
      expect(extracted.exif?.focalLength, '50mm');
      expect(extracted.exif?.aperture, 'f/1.4');
      expect(extracted.exif?.shutterSpeed, '1/1250s');
      expect(extracted.exif?.iso, 100);

      // Also verify fallback segment-aware scanner (no TIFF header) never truncates
      // at the internal APP1 thumbnail's 0xFF 0xD9.
      final opaqueWrapper = BytesBuilder(copy: false)
        ..add(utf8.encode('OPAQUE_RAW_CONTAINER_V1'))
        ..add(tinyThumb)
        ..add(Uint8List(32))
        ..add(fullResWithEmbeddedThumb)
        ..add(Uint8List(64));
      final scanned = RawPreviewExtractor.extract(
        opaqueWrapper.takeBytes(),
        filename: 'DSC_8890.X3F',
      );
      expect(scanned, isNotNull);
      expect(scanned!.jpegBytes, orderedEquals(fullResWithEmbeddedThumb));
      expect(scanned.sourceLabel, 'Sigma X3F 内嵌预览');
    });

    test('Canon CR3 with nested moov -> uuid -> PRVW/THMB + CMT1/CMT2 merges EXIF and prefers PRVW', () {
      final tinyThmb = JpegFixtureGenerator.generateSceneJpeg(
        seed: 21,
        width: 64,
        height: 48,
      );
      // Real Canon CR3 PRVW JPEGs often have no internal APP1 EXIF segment;
      // EXIF lives in moov -> uuid -> CMT1 (IFD0) + CMT2 (ExifIFD).
      final fullPrvwNoExif = JpegFixtureGenerator.generateSceneJpeg(
        seed: 22,
        width: 320,
        height: 240,
        targetMinBytes: 16000,
      );

      final cmt1 = _buildMinimalTiffIfd([
        _TiffTagSpec.ascii(0x010F, 'Canon'),
        _TiffTagSpec.ascii(0x0110, 'Canon EOS R5 Mark II'),
        _TiffTagSpec.ascii(0x0132, '2026:12:01 09:30:00'),
      ]);
      final cmt2 = _buildMinimalTiffIfd([
        _TiffTagSpec.rational(0x829A, 1, 1000),
        _TiffTagSpec.rational(0x829D, 20, 10),
        _TiffTagSpec.short(0x8827, 400),
        _TiffTagSpec.ascii(0x9003, '2026:12:01 09:30:15'),
        _TiffTagSpec.rational(0x920A, 500, 10),
        _TiffTagSpec.ascii(0xA434, 'RF 28-70mm F2L USM'),
      ]);

      final cr3Bytes = _buildRealisticNestedCr3(
        cmt1: cmt1,
        cmt2: cmt2,
        thmbJpeg: tinyThmb,
        prvwJpeg: fullPrvwNoExif,
      );

      final extracted = RawPreviewExtractor.extract(
        cr3Bytes,
        filename: 'IMG_5102.CR3',
      );
      expect(extracted, isNotNull);
      expect(extracted!.jpegBytes, orderedEquals(fullPrvwNoExif));
      expect(extracted.sourceLabel, 'Canon CR3 PRVW 内嵌预览');
      expect(extracted.exif?.make, 'Canon');
      expect(extracted.exif?.model, 'Canon EOS R5 Mark II');
      expect(extracted.exif?.lensModel, 'RF 28-70mm F2L USM');
      expect(extracted.exif?.focalLength, '50mm');
      expect(extracted.exif?.aperture, 'f/2');
      expect(extracted.exif?.shutterSpeed, '1/1000s');
      expect(extracted.exif?.iso, 400);
      expect(extracted.exif?.dateTaken, DateTime(2026, 12, 1, 9, 30, 15));

      // Direct ExifParser.parse on CR3 container also merges CMT1 + CMT2
      final directExif = ExifParser.parse(cr3Bytes);
      expect(directExif, isNotNull);
      expect(directExif!.make, 'Canon');
      expect(directExif.model, 'Canon EOS R5 Mark II');
      expect(directExif.lensModel, 'RF 28-70mm F2L USM');
      expect(directExif.iso, 400);
    });

    test('Panasonic RW2 (II 55 00 + tag 0x002E) extracts preview and merges EXIF', () {
      const embeddedExif = CameraExifInfo(
        lensModel: 'LUMIX S PRO 50mm F1.4',
        focalLength: '50mm',
        aperture: 'f/1.4',
        shutterSpeed: '1/500s',
        iso: 200,
      );
      final previewJpeg = JpegFixtureGenerator.generateSceneJpeg(
        seed: 31,
        width: 320,
        height: 240,
        targetMinBytes: 12000,
        exif: embeddedExif,
      );
      final rw2Bytes = _buildPanasonicRw2(
        make: 'Panasonic',
        model: 'DC-S5M2',
        previewJpeg: previewJpeg,
      );

      final extracted = RawPreviewExtractor.extract(
        rw2Bytes,
        filename: 'P1040221.RW2',
      );
      expect(extracted, isNotNull);
      expect(extracted!.jpegBytes, orderedEquals(previewJpeg));
      expect(extracted.sourceLabel, 'Lumix RW2 内嵌高清预览');
      expect(extracted.exif?.make, 'Panasonic');
      expect(extracted.exif?.model, 'DC-S5M2');
      expect(extracted.exif?.lensModel, 'LUMIX S PRO 50mm F1.4');
      expect(extracted.exif?.iso, 200);

      // Direct ExifParser.parse on RW2 merges IFD0 Make/Model + tag 0x002E JPEG EXIF
      final directExif = ExifParser.parse(rw2Bytes);
      expect(directExif, isNotNull);
      expect(directExif!.make, 'Panasonic');
      expect(directExif.model, 'DC-S5M2');
      expect(directExif.lensModel, 'LUMIX S PRO 50mm F1.4');
      expect(directExif.aperture, 'f/1.4');
      expect(directExif.iso, 200);
    });

    test('Olympus/OM System ORF (II RO & II RS) extracts full preview and EXIF', () {
      const exif = CameraExifInfo(
        make: 'OM Digital Solutions',
        model: 'OM-1',
        lensModel: 'M.Zuiko Digital ED 12-40mm F2.8 PRO II',
        focalLength: '40mm',
        aperture: 'f/2.8',
        shutterSpeed: '1/800s',
        iso: 250,
      );
      final previewJpeg = JpegFixtureGenerator.generateSceneJpeg(
        seed: 41,
        width: 320,
        height: 240,
        targetMinBytes: 14000,
        exif: exif,
      );

      for (final magic in [
        [0x52, 0x4F], // II RO
        [0x53, 0x52], // II RS (LE)
      ]) {
        final orfBytes = _buildOlympusOrf(
          magic2: magic[0],
          magic3: magic[1],
          previewJpeg: previewJpeg,
          exif: exif,
        );
        final extracted = RawPreviewExtractor.extract(
          orfBytes,
          filename: 'PA010099.ORF',
        );
        expect(extracted, isNotNull);
        expect(extracted!.jpegBytes, orderedEquals(previewJpeg));
        expect(extracted.sourceLabel, 'OM System ORF 内嵌高清预览');
        expect(extracted.exif?.make, 'OM Digital Solutions');
        expect(extracted.exif?.model, 'OM-1');
        expect(extracted.exif?.iso, 250);

        final directExif = ExifParser.parse(orfBytes);
        expect(directExif?.model, 'OM-1');
      }
    });

    test('ExifParser.parse directly parses Fujifilm RAF embedded EXIF', () {
      final rafBytes = JpegFixtureGenerator.generateRafFixture(
        seed: 55,
        totalBytes: 32 * 1024,
        exif: const CameraExifInfo(
          make: 'FUJIFILM',
          model: 'X-T5',
          lensModel: 'XF 35mm F1.4 R',
          focalLength: '35mm',
          aperture: 'f/1.4',
          shutterSpeed: '1/2000s',
          iso: 125,
        ),
      );
      final exif = ExifParser.parse(rafBytes);
      expect(exif, isNotNull);
      expect(exif!.make, 'FUJIFILM');
      expect(exif.model, 'X-T5');
      expect(exif.lensModel, 'XF 35mm F1.4 R');
      expect(exif.iso, 125);
    });
  });

  group('PTP/IP cancel wake-up & 0x9805 bulk prop list tail pagination', () {
    test('PtpIpTransport.sendCommandStreaming wakes immediately on cancelToken during stalled read', () async {
      final server = await ServerSocket.bind('127.0.0.1', 0);
      final cancelSeen = Completer<int>();
      final sockets = <Socket>[];
      server.listen((sock) {
        sockets.add(sock);
        final decoder = PtpIpFrameDecoder();
        sock.listen((chunk) {
          decoder.addChunk(chunk);
          for (final pkt in decoder.drainPackets()) {
            if (pkt is InitCommandRequestPacket) {
              sock.add(
                InitCommandAckPacket(
                  connectionNumber: 1,
                  cameraGuid: Uint8List(16),
                  cameraName: 'StallCam',
                ).encode(),
              );
            } else if (pkt is InitEventRequestPacket) {
              sock.add(const InitEventAckPacket().encode());
            } else if (pkt is CmdRequestPacket) {
              // Intentionally stall: send nothing until CancelTransaction arrives!
            } else if (pkt is CancelTransactionPacket) {
              if (!cancelSeen.isCompleted) {
                cancelSeen.complete(pkt.transactionId);
              }
              sock.add(
                CmdResponsePacket(
                  responseCode: PtpResponseCodes.transactionCancelled,
                  transactionId: pkt.transactionId,
                ).encode(),
              );
            }
          }
        });
      });

      final transport = PtpIpTransport(
        host: '127.0.0.1',
        port: server.port,
      );
      try {
        await transport.connect();
        final token = CancelToken();
        final sw = Stopwatch()..start();
        Timer(const Duration(milliseconds: 80), token.cancel);

        await expectLater(
          transport.sendCommandStreaming(
            PtpOpcodes.getObject,
            params: [0x00010001],
            onDataChunk: (_, __) {},
            cancelToken: token,
            timeout: const Duration(seconds: 60),
          ),
          throwsA(isA<PtpException>()),
        );
        sw.stop();
        // Must wake in well under 2 seconds rather than blocking for 60s timeout.
        expect(sw.elapsedMilliseconds, lessThan(2000));
        expect(
          await cancelSeen.future.timeout(const Duration(seconds: 1)),
          greaterThan(0),
        );
      } finally {
        await transport.disconnect();
        for (final s in sockets) {
          s.destroy();
        }
        await server.close();
      }
    });

    test('PtpEngine.listMediaPage does not fall through to GetObjectInfo on empty 0x9805 tail page and refreshes on offset 0', () async {
      // 1 photo + 2 association handles = 3 handles total (<= 150)
      final transport = _FakePropListFallbackTransport(
        mode: 'nikon_z5_unlisted_proplist',
        handleCount: 3,
        associationHandles: const {0x00010002, 0x00010003},
      );
      final engine = PtpEngine(transport);
      await engine.openSession();

      // Page 0: returns 1 photo from 0x9805 without GetObjectInfo
      final page0 = await engine.listMediaPage(offset: 0, limit: 36);
      expect(page0.length, 1);
      expect(page0.first.filename, 'DSC_2875.JPG');
      expect(transport.propListCalls, 1);
      expect(transport.getObjectInfoCalls, 0);

      // Tail page (offset=1 < handles.length=3): 0x9805 returns [] and MUST NOT
      // fall through into per-handle GetObjectInfo loop!
      final page1 = await engine.listMediaPage(offset: 1, limit: 36);
      expect(page1, isEmpty);
      expect(transport.propListCalls, 1);
      expect(transport.getObjectInfoCalls, 0);

      // Manual reload (offset=0): must forceRefresh 0x9805 cache!
      final refreshed = await engine.listMediaPage(offset: 0, limit: 36);
      expect(refreshed.length, 1);
      expect(transport.propListCalls, 2);
      expect(transport.getObjectInfoCalls, 0);
    });
  });
}

/// Appends an embedded thumbnail JPEG (`0xFF 0xD8 ... 0xFF 0xD9`) inside the
/// JPEG's APP1 (`0xFF 0xE1`) EXIF segment and updates its 2-byte segment length
/// so naive EOI scanners would truncate prematurely right inside APP1.
Uint8List _injectApp1ThumbnailIntoJpeg(Uint8List jpeg, Uint8List thumbJpeg) {
  var pos = 2; // Skip SOI
  while (pos + 4 <= jpeg.length && jpeg[pos] == 0xFF) {
    final marker = jpeg[pos + 1];
    final segLen = (jpeg[pos + 2] << 8) | jpeg[pos + 3];
    if (marker == 0xE1) {
      final newSegLen = segLen + thumbJpeg.length;
      final out = BytesBuilder(copy: false)
        ..add(jpeg.sublist(0, pos + 2))
        ..add([(newSegLen >> 8) & 0xFF, newSegLen & 0xFF])
        ..add(jpeg.sublist(pos + 4, pos + 2 + segLen))
        ..add(thumbJpeg)
        ..add(jpeg.sublist(pos + 2 + segLen));
      return out.takeBytes();
    }
    pos += 2 + segLen;
  }
  throw StateError('No APP1 segment found in generated JPEG');
}

class _TiffTagSpec {
  _TiffTagSpec._({
    required this.tag,
    required this.type,
    required this.count,
    this.scalar = 0,
    this.inlineBytes,
    this.extraBytes,
  });

  factory _TiffTagSpec.ascii(int tag, String text) {
    final encoded = Uint8List.fromList([...utf8.encode(text), 0]);
    if (encoded.length <= 4) {
      return _TiffTagSpec._(
        tag: tag,
        type: 2,
        count: encoded.length,
        inlineBytes: encoded,
      );
    }
    return _TiffTagSpec._(
      tag: tag,
      type: 2,
      count: encoded.length,
      extraBytes: encoded,
    );
  }

  factory _TiffTagSpec.short(int tag, int value) =>
      _TiffTagSpec._(tag: tag, type: 3, count: 1, scalar: value);

  factory _TiffTagSpec.long(int tag, int value) =>
      _TiffTagSpec._(tag: tag, type: 4, count: 1, scalar: value);

  factory _TiffTagSpec.longArray(int tag, List<int> values) {
    final buf = Uint8List(values.length * 4);
    final v = ByteData.sublistView(buf);
    for (var i = 0; i < values.length; i++) {
      v.setUint32(i * 4, values[i], Endian.little);
    }
    return _TiffTagSpec._(
      tag: tag,
      type: 4,
      count: values.length,
      extraBytes: buf,
    );
  }

  factory _TiffTagSpec.rational(int tag, int num, int den) {
    final buf = Uint8List(8);
    final v = ByteData.sublistView(buf);
    v.setUint32(0, num, Endian.little);
    v.setUint32(4, den, Endian.little);
    return _TiffTagSpec._(tag: tag, type: 5, count: 1, extraBytes: buf);
  }

  factory _TiffTagSpec.undefinedPtr(int tag, int count, int offset) =>
      _TiffTagSpec._(tag: tag, type: 7, count: count, scalar: offset);

  final int tag;
  final int type;
  final int count;
  final int scalar;
  final Uint8List? inlineBytes;
  final Uint8List? extraBytes;
  int resolvedOffset = 0;
}

Uint8List _buildMinimalTiffIfd(
  List<_TiffTagSpec> entries, {
  int magic2 = 0x2A,
  int magic3 = 0x00,
  int ifd0Offset = 8,
}) {
  final ifdSize = 2 + entries.length * 12 + 4;
  var cursor = ifd0Offset + ifdSize;
  final heap = BytesBuilder(copy: false);
  for (final e in entries) {
    if (e.extraBytes != null) {
      e.resolvedOffset = cursor;
      heap.add(e.extraBytes!);
      cursor += e.extraBytes!.length;
    }
  }
  final out = Uint8List(cursor);
  final view = ByteData.sublistView(out);
  out[0] = 0x49;
  out[1] = 0x49;
  out[2] = magic2;
  out[3] = magic3;
  view.setUint32(4, ifd0Offset, Endian.little);
  _writeTiffIfd(out, view, ifd0Offset, entries, nextIfdOffset: 0);
  out.setRange(ifd0Offset + ifdSize, cursor, heap.takeBytes());
  return out;
}

void _writeTiffIfd(
  Uint8List out,
  ByteData view,
  int offset,
  List<_TiffTagSpec> entries, {
  required int nextIfdOffset,
}) {
  view.setUint16(offset, entries.length, Endian.little);
  var p = offset + 2;
  for (final e in entries) {
    view.setUint16(p, e.tag, Endian.little);
    view.setUint16(p + 2, e.type, Endian.little);
    view.setUint32(p + 4, e.count, Endian.little);
    if (e.extraBytes != null) {
      view.setUint32(p + 8, e.resolvedOffset, Endian.little);
    } else if (e.inlineBytes != null) {
      for (var i = 0; i < 4; i++) {
        out[p + 8 + i] = i < e.inlineBytes!.length ? e.inlineBytes![i] : 0;
      }
    } else if (e.type == 3) {
      view.setUint16(p + 8, e.scalar, Endian.little);
    } else {
      view.setUint32(p + 8, e.scalar, Endian.little);
    }
    p += 12;
  }
  view.setUint32(p, nextIfdOffset, Endian.little);
}

Uint8List _buildRealisticNefWithSubIfd({
  required Uint8List tinyIfd0Thumb,
  required Uint8List fullResSubIfdPreview,
  required CameraExifInfo exif,
}) {
  // Layout:
  // 0..7    TIFF LE header (ifd0=8)
  // IFD0:   Make, Model, 0x0201/0x0202 (tiny thumb), 0x014A SubIFDs [subIfd0, subIfd1]
  // SubIFD0: RAW placeholder (compression=1, no JPEG)
  // SubIFD1: Full-res preview JPEG via 0x0201 / 0x0202
  // Heap:   ASCII strings + SubIFDs array + tinyThumb + fullResSubIfdPreview
  const ifd0Offset = 8;
  const ifd0Count = 5;
  final subIfd0Offset = ifd0Offset + 2 + ifd0Count * 12 + 4;
  final subIfd1Offset = subIfd0Offset + 2 + 1 * 12 + 4;
  final heapStart = subIfd1Offset + 2 + 2 * 12 + 4;

  final makeTag = _TiffTagSpec.ascii(0x010F, exif.make ?? 'NIKON CORPORATION');
  final modelTag = _TiffTagSpec.ascii(0x0110, exif.model ?? 'NIKON Z 8');
  final subIfdArrayTag = _TiffTagSpec.longArray(
    0x014A,
    [subIfd0Offset, subIfd1Offset],
  );

  var cursor = heapStart;
  final heap = BytesBuilder(copy: false);
  for (final t in [makeTag, modelTag, subIfdArrayTag]) {
    if (t.extraBytes != null) {
      t.resolvedOffset = cursor;
      heap.add(t.extraBytes!);
      cursor += t.extraBytes!.length;
    }
  }
  final tinyThumbOffset = cursor;
  heap.add(tinyIfd0Thumb);
  cursor += tinyIfd0Thumb.length;

  final fullResOffset = cursor;
  heap.add(fullResSubIfdPreview);
  cursor += fullResSubIfdPreview.length;

  final out = Uint8List(cursor + 64);
  final view = ByteData.sublistView(out);
  out[0] = 0x49;
  out[1] = 0x49;
  view.setUint16(2, 42, Endian.little);
  view.setUint32(4, ifd0Offset, Endian.little);

  _writeTiffIfd(
    out,
    view,
    ifd0Offset,
    [
      makeTag,
      modelTag,
      subIfdArrayTag,
      _TiffTagSpec.long(0x0201, tinyThumbOffset),
      _TiffTagSpec.long(0x0202, tinyIfd0Thumb.length),
    ],
    nextIfdOffset: 0,
  );
  _writeTiffIfd(
    out,
    view,
    subIfd0Offset,
    [_TiffTagSpec.short(0x0103, 1)],
    nextIfdOffset: 0,
  );
  _writeTiffIfd(
    out,
    view,
    subIfd1Offset,
    [
      _TiffTagSpec.long(0x0201, fullResOffset),
      _TiffTagSpec.long(0x0202, fullResSubIfdPreview.length),
    ],
    nextIfdOffset: 0,
  );
  out.setRange(heapStart, cursor, heap.takeBytes());
  return out;
}

Uint8List _isoBox(String type, Uint8List payload, {bool useExtended64 = false}) {
  final headerLen = useExtended64 ? 16 : 8;
  final totalLen = headerLen + payload.length;
  final out = Uint8List(totalLen);
  final view = ByteData.sublistView(out);
  if (useExtended64) {
    view.setUint32(0, 1, Endian.big);
    out.setRange(4, 8, utf8.encode(type));
    view.setUint32(8, 0, Endian.big);
    view.setUint32(12, totalLen, Endian.big);
  } else {
    view.setUint32(0, totalLen, Endian.big);
    out.setRange(4, 8, utf8.encode(type));
  }
  out.setRange(headerLen, totalLen, payload);
  return out;
}

Uint8List _buildRealisticNestedCr3({
  required Uint8List cmt1,
  required Uint8List cmt2,
  required Uint8List thmbJpeg,
  required Uint8List prvwJpeg,
}) {
  final ftyp = _isoBox('ftyp', Uint8List.fromList(utf8.encode('crx \x00\x00\x00\x00crx isom')));

  // THMB payload: 16-byte Canon THMB header + tiny JPEG
  final thmbPayload = BytesBuilder(copy: false)
    ..add(Uint8List(16))
    ..add(thmbJpeg);
  final thmbBox = _isoBox('THMB', thmbPayload.takeBytes());

  // PRVW payload: 16-byte Canon PRVW header + full preview JPEG
  final prvwPayload = BytesBuilder(copy: false)
    ..add(Uint8List(16))
    ..add(prvwJpeg);
  final prvwBox = _isoBox('PRVW', prvwPayload.takeBytes(), useExtended64: true);

  // Canon metadata UUID (moov -> uuid -> CMT1, CMT2, THMB, PRVW)
  final canonMetaUuid = Uint8List.fromList([
    0x85, 0xC0, 0xB6, 0x87, 0x82, 0x0F, 0x11, 0xE0,
    0x81, 0x11, 0xF4, 0xCE, 0x46, 0x2B, 0x6A, 0x48,
  ]);
  final uuidPayload = BytesBuilder(copy: false)
    ..add(canonMetaUuid)
    ..add(_isoBox('CMT1', cmt1))
    ..add(_isoBox('CMT2', cmt2))
    ..add(thmbBox)
    ..add(prvwBox);
  final uuidBox = _isoBox('uuid', uuidPayload.takeBytes());
  final moovBox = _isoBox('moov', uuidBox);

  final out = BytesBuilder(copy: false)
    ..add(ftyp)
    ..add(moovBox)
    ..add(Uint8List(64));
  return out.takeBytes();
}

Uint8List _buildPanasonicRw2({
  required String make,
  required String model,
  required Uint8List previewJpeg,
}) {
  const ifd0Offset = 0x18;
  final makeTag = _TiffTagSpec.ascii(0x010F, make);
  final modelTag = _TiffTagSpec.ascii(0x0110, model);
  const tagCount = 3;
  final heapStart = ifd0Offset + 2 + tagCount * 12 + 4;

  var cursor = heapStart;
  final heap = BytesBuilder(copy: false);
  for (final t in [makeTag, modelTag]) {
    if (t.extraBytes != null) {
      t.resolvedOffset = cursor;
      heap.add(t.extraBytes!);
      cursor += t.extraBytes!.length;
    }
  }
  final jpegOffset = cursor;
  // Add 4 trailing zero padding bytes like real RW2 JpgFromRaw blobs.
  final paddedLength = previewJpeg.length + 4;
  heap.add(previewJpeg);
  heap.add(Uint8List(4));
  cursor += paddedLength;

  final out = Uint8List(cursor + 32);
  final view = ByteData.sublistView(out);
  out[0] = 0x49;
  out[1] = 0x49;
  out[2] = 0x55;
  out[3] = 0x00;
  view.setUint32(4, ifd0Offset, Endian.little);
  _writeTiffIfd(
    out,
    view,
    ifd0Offset,
    [
      makeTag,
      modelTag,
      _TiffTagSpec.undefinedPtr(0x002E, paddedLength, jpegOffset),
    ],
    nextIfdOffset: 0,
  );
  out.setRange(heapStart, cursor, heap.takeBytes());
  return out;
}

Uint8List _buildOlympusOrf({
  required int magic2,
  required int magic3,
  required Uint8List previewJpeg,
  required CameraExifInfo exif,
}) {
  // IFD0 has Make/Model -> nextIfdOffset points to IFD1 with StripOffsets/StripByteCounts
  const ifd0Offset = 8;
  final makeTag = _TiffTagSpec.ascii(0x010F, exif.make ?? 'OM Digital Solutions');
  final modelTag = _TiffTagSpec.ascii(0x0110, exif.model ?? 'OM-1');
  final ifd1Offset = ifd0Offset + 2 + 2 * 12 + 4;
  final heapStart = ifd1Offset + 2 + 3 * 12 + 4;

  var cursor = heapStart;
  final heap = BytesBuilder(copy: false);
  for (final t in [makeTag, modelTag]) {
    if (t.extraBytes != null) {
      t.resolvedOffset = cursor;
      heap.add(t.extraBytes!);
      cursor += t.extraBytes!.length;
    }
  }
  final jpegOffset = cursor;
  heap.add(previewJpeg);
  cursor += previewJpeg.length;

  final out = Uint8List(cursor + 32);
  final view = ByteData.sublistView(out);
  out[0] = 0x49;
  out[1] = 0x49;
  out[2] = magic2;
  out[3] = magic3;
  view.setUint32(4, ifd0Offset, Endian.little);
  _writeTiffIfd(
    out,
    view,
    ifd0Offset,
    [makeTag, modelTag],
    nextIfdOffset: ifd1Offset,
  );
  _writeTiffIfd(
    out,
    view,
    ifd1Offset,
    [
      _TiffTagSpec.short(0x0103, 7), // JPEG compression
      _TiffTagSpec.long(0x0111, jpegOffset),
      _TiffTagSpec.long(0x0117, previewJpeg.length),
    ],
    nextIfdOffset: 0,
  );
  out.setRange(heapStart, cursor, heap.takeBytes());
  return out;
}

class _FakePropListFallbackTransport implements PtpTransport {
  _FakePropListFallbackTransport({
    required this.mode,
    this.handleCount = 1,
    this.associationHandles = const <int>{},
  });

  final String mode;
  final int handleCount;
  final Set<int> associationHandles;
  bool _connected = false;
  int getObjectInfoCalls = 0;
  int getObjectHandlesCalls = 0;
  int propListCalls = 0;

  @override
  bool get isConnected => _connected;

  @override
  String get transportLabel => 'FakePTP';

  @override
  Stream<PtpEvent> get events => const Stream<PtpEvent>.empty();

  @override
  Future<void> connect() async {
    _connected = true;
  }

  @override
  Future<void> disconnect() async {
    _connected = false;
  }

  @override
  Future<PtpCommandResult> sendCommand(
    int opcode, {
    List<int> params = const [],
    Uint8List? dataOut,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    switch (opcode) {
      case PtpOpcodes.getDeviceInfo:
        final w = PtpWriter();
        w.writeUint16(100);
        w.writeUint32(0);
        w.writeUint16(100);
        w.writePtpString('');
        w.writeUint16(0);
        w.writeUint16Array([
          PtpOpcodes.getDeviceInfo,
          PtpOpcodes.openSession,
          PtpOpcodes.getStorageIds,
          PtpOpcodes.getStorageInfo,
          PtpOpcodes.getObjectHandles,
          PtpOpcodes.getObjectInfo,
          PtpOpcodes.getPartialObject,
          if (mode != 'nikon_z5_unlisted_proplist') PtpOpcodes.getObjectPropList,
        ]);
        w.writeUint16Array(const []);
        w.writeUint16Array(const []);
        w.writeUint16Array(const []);
        w.writeUint16Array(const []);
        w.writePtpString('Nikon');
        w.writePtpString('Z 5');
        w.writePtpString('1.42');
        w.writePtpString('8002847');
        return PtpCommandResult(
          responseCode: PtpResponseCodes.ok,
          params: const [],
          data: w.toBytes(),
        );
      case PtpOpcodes.openSession:
      case PtpOpcodes.closeSession:
        return PtpCommandResult(
          responseCode: PtpResponseCodes.ok,
          params: const [],
          data: Uint8List(0),
        );
      case PtpOpcodes.getStorageIds:
        final w = PtpWriter()..writeUint32Array([CameraProtocolConstants.slot1StorageId]);
        return PtpCommandResult(
          responseCode: PtpResponseCodes.ok,
          params: const [],
          data: w.toBytes(),
        );
      case PtpOpcodes.getStorageInfo:
        final w = PtpWriter()
          ..writeUint16(4)
          ..writeUint16(2)
          ..writeUint16(0)
          ..writeUint64(64 * 1024 * 1024 * 1024)
          ..writeUint64(32 * 1024 * 1024 * 1024)
          ..writeUint32(1000)
          ..writePtpString('SD Card 1')
          ..writePtpString('');
        return PtpCommandResult(
          responseCode: PtpResponseCodes.ok,
          params: const [],
          data: w.toBytes(),
        );
      case PtpOpcodes.getObjectHandles:
        getObjectHandlesCalls++;
        final w = PtpWriter()
          ..writeUint32Array([
            for (var i = 0; i < handleCount; i++) 0x00010001 + i,
          ]);
        return PtpCommandResult(
          responseCode: PtpResponseCodes.ok,
          params: const [],
          data: w.toBytes(),
        );
      case PtpOpcodes.getObjectPropList:
        propListCalls++;
        if (mode == 'nikon_z5_unlisted_proplist') {
          final w = PtpWriter()
            ..writeUint32(6)
            ..writeUint32(0x00010001)
            ..writeUint16(PtpObjectPropCodes.storageId)
            ..writeUint16(PtpDataTypes.uint32)
            ..writeUint32(CameraProtocolConstants.slot1StorageId)
            ..writeUint32(0x00010001)
            ..writeUint16(PtpObjectPropCodes.objectFormat)
            ..writeUint16(PtpDataTypes.uint16)
            ..writeUint16(PtpObjectFormats.jpeg)
            ..writeUint32(0x00010001)
            ..writeUint16(PtpObjectPropCodes.objectCompressedSize)
            ..writeUint16(PtpDataTypes.uint64)
            ..writeUint64(8675084)
            ..writeUint32(0x00010001)
            ..writeUint16(PtpObjectPropCodes.objectFileName)
            ..writeUint16(PtpDataTypes.string)
            ..writePtpString('DSC_2875.JPG')
            ..writeUint32(0x00010001)
            ..writeUint16(PtpObjectPropCodes.imagePixWidth)
            ..writeUint16(PtpDataTypes.uint32)
            ..writeUint32(6016)
            ..writeUint32(0x00010001)
            ..writeUint16(PtpObjectPropCodes.imagePixHeight)
            ..writeUint16(PtpDataTypes.uint32)
            ..writeUint32(4016);
          return PtpCommandResult(
            responseCode: PtpResponseCodes.ok,
            params: const [],
            data: w.toBytes(),
          );
        }
        if (mode == 'non_ok') {
          return PtpCommandResult(
            responseCode: PtpResponseCodes.generalError,
            params: const [],
            data: Uint8List(0),
          );
        }
        // Corrupted payload with unknown MTP dataType 0x7777 that throws during parse.
        final w = PtpWriter()
          ..writeUint32(1)
          ..writeUint32(0x00010001)
          ..writeUint16(0xDC01)
          ..writeUint16(0x7777);
        return PtpCommandResult(
          responseCode: PtpResponseCodes.ok,
          params: const [],
          data: w.toBytes(),
        );
      case PtpOpcodes.getPartialObject:
        return PtpCommandResult(
          responseCode: PtpResponseCodes.ok,
          params: const [],
          data: Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE1, 0x00, 0x10]),
        );
      case PtpOpcodes.getObjectInfo:
        getObjectInfoCalls++;
        final reqHandle = params.isNotEmpty ? params.first : 0x00010001;
        final isAssoc = associationHandles.contains(reqHandle);
        final seqNum = (reqHandle - 0x00010000).clamp(1, 9999);
        final w = PtpWriter()
          ..writeUint32(CameraProtocolConstants.slot1StorageId)
          ..writeUint16(
            isAssoc ? PtpObjectFormats.association : PtpObjectFormats.tiffEp,
          )
          ..writeUint16(0)
          ..writeUint32(isAssoc ? 0 : 31457280)
          ..writeUint16(PtpObjectFormats.jpeg)
          ..writeUint32(0)
          ..writeUint32(160)
          ..writeUint32(120)
          ..writeUint32(6016)
          ..writeUint32(4016)
          ..writeUint32(24)
          ..writeUint32(0)
          ..writeUint16(isAssoc ? 1 : 0)
          ..writeUint32(0)
          ..writeUint32(0)
          ..writePtpString(
            isAssoc
                ? '100NCZ_5'
                : 'DSC_${seqNum.toString().padLeft(4, '0')}.NEF',
          )
          ..writePtpString('20261205T102600')
          ..writePtpString('')
          ..writePtpString('');
        return PtpCommandResult(
          responseCode: PtpResponseCodes.ok,
          params: const [],
          data: w.toBytes(),
        );
      default:
        return PtpCommandResult(
          responseCode: PtpResponseCodes.operationNotSupported,
          params: const [],
          data: Uint8List(0),
        );
    }
  }

  @override
  Future<PtpCommandResult> sendCommandStreaming(
    int opcode, {
    List<int> params = const [],
    Uint8List? dataOut,
    required DataChunkHandler onDataChunk,
    CancelToken? cancelToken,
    Duration timeout = const Duration(seconds: 120),
  }) async {
    return sendCommand(opcode, params: params, dataOut: dataOut, timeout: timeout);
  }
}

class _ChronoPropListTransport implements PtpTransport {
  _ChronoPropListTransport(this.propListBytes);

  final Uint8List propListBytes;
  bool _connected = false;

  @override
  bool get isConnected => _connected;

  @override
  String get transportLabel => 'ChronoFake';

  @override
  Stream<PtpEvent> get events => const Stream<PtpEvent>.empty();

  @override
  Future<void> connect() async => _connected = true;

  @override
  Future<void> disconnect() async => _connected = false;

  @override
  Future<PtpCommandResult> sendCommand(
    int opcode, {
    List<int> params = const [],
    Uint8List? dataOut,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    switch (opcode) {
      case PtpOpcodes.getDeviceInfo:
        final w = PtpWriter()
          ..writeUint16(100)
          ..writeUint32(0)
          ..writeUint16(100)
          ..writePtpString('')
          ..writeUint16(0)
          ..writeUint16Array([
            PtpOpcodes.getDeviceInfo,
            PtpOpcodes.openSession,
            PtpOpcodes.getStorageIds,
            PtpOpcodes.getStorageInfo,
            PtpOpcodes.getObjectHandles,
            PtpOpcodes.getObjectPropList,
          ])
          ..writeUint16Array(const [])
          ..writeUint16Array(const [])
          ..writeUint16Array(const [])
          ..writeUint16Array(const [])
          ..writePtpString('Nikon')
          ..writePtpString('Z 5')
          ..writePtpString('1.50')
          ..writePtpString('8002847');
        return PtpCommandResult(
          responseCode: PtpResponseCodes.ok,
          params: const [],
          data: w.toBytes(),
        );
      case PtpOpcodes.openSession:
      case PtpOpcodes.closeSession:
        return PtpCommandResult(
          responseCode: PtpResponseCodes.ok,
          params: const [],
          data: Uint8List(0),
        );
      case PtpOpcodes.getStorageIds:
        final w = PtpWriter()..writeUint32Array([0x00010001, 0x00020001]);
        return PtpCommandResult(
          responseCode: PtpResponseCodes.ok,
          params: const [],
          data: w.toBytes(),
        );
      case PtpOpcodes.getStorageInfo:
        final w = PtpWriter()
          ..writeUint16(0x0004)
          ..writeUint16(0x0002)
          ..writeUint16(0x0000)
          ..writeUint64(64 * 1024 * 1024 * 1024)
          ..writeUint64(32 * 1024 * 1024 * 1024)
          ..writeUint32(0)
          ..writePtpString('SD')
          ..writePtpString('');
        return PtpCommandResult(
          responseCode: PtpResponseCodes.ok,
          params: const [],
          data: w.toBytes(),
        );
      case PtpOpcodes.getObjectHandles:
        final w = PtpWriter()
          ..writeUint32Array([0x00010001, 0x00010002, 0x00010003]);
        return PtpCommandResult(
          responseCode: PtpResponseCodes.ok,
          params: const [],
          data: w.toBytes(),
        );
      case PtpOpcodes.getObjectPropList:
        return PtpCommandResult(
          responseCode: PtpResponseCodes.ok,
          params: const [],
          data: propListBytes,
        );
      default:
        return PtpCommandResult(
          responseCode: PtpResponseCodes.operationNotSupported,
          params: const [],
          data: Uint8List(0),
        );
    }
  }

  @override
  Future<PtpCommandResult> sendCommandStreaming(
    int opcode, {
    List<int> params = const [],
    Uint8List? dataOut,
    required DataChunkHandler onDataChunk,
    CancelToken? cancelToken,
    Duration timeout = const Duration(seconds: 120),
  }) =>
      sendCommand(opcode, params: params, dataOut: dataOut, timeout: timeout);
}

class _FourGbEdgeTransport implements PtpTransport {
  bool _connected = false;
  int propValue64Calls = 0;
  int partial32Calls = 0;
  bool sawMidStreamStepDownTo1MiB = false;

  @override
  bool get isConnected => _connected;

  @override
  String get transportLabel => '4GiB edge fake';

  @override
  Stream<PtpEvent> get events => const Stream<PtpEvent>.empty();

  @override
  Future<void> connect() async => _connected = true;

  @override
  Future<void> disconnect() async => _connected = false;

  @override
  Future<PtpCommandResult> sendCommand(
    int opcode, {
    List<int> params = const [],
    Uint8List? dataOut,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    switch (opcode) {
      case PtpOpcodes.getDeviceInfo:
        final w = PtpWriter()
          ..writeUint16(100)
          ..writeUint32(0)
          ..writeUint16(100)
          ..writePtpString('')
          ..writeUint16(0)
          // Intentionally omit 0x9803 (GetObjectPropValue) and 0x95C1 (GetPartialObject64)
          // just like Nikon Z5 firmware!
          ..writeUint16Array([
            PtpOpcodes.getDeviceInfo,
            PtpOpcodes.openSession,
            PtpOpcodes.getStorageIds,
            PtpOpcodes.getStorageInfo,
            PtpOpcodes.getObjectHandles,
            PtpOpcodes.getObjectInfo,
            PtpOpcodes.getPartialObject,
          ])
          ..writeUint16Array(const [])
          ..writeUint16Array(const [])
          ..writeUint16Array(const [])
          ..writeUint16Array(const [])
          ..writePtpString('Nikon')
          ..writePtpString('Z 5')
          ..writePtpString('1.50')
          ..writePtpString('8002847');
        return PtpCommandResult(
          responseCode: PtpResponseCodes.ok,
          params: const [],
          data: w.toBytes(),
        );
      case PtpOpcodes.openSession:
      case PtpOpcodes.closeSession:
        return PtpCommandResult(
          responseCode: PtpResponseCodes.ok,
          params: const [],
          data: Uint8List(0),
        );
      case PtpOpcodes.getStorageIds:
        return PtpCommandResult(
          responseCode: PtpResponseCodes.ok,
          params: const [],
          data: (PtpWriter()..writeUint32Array([0x00010001])).toBytes(),
        );
      case PtpOpcodes.getStorageInfo:
        final w = PtpWriter()
          ..writeUint16(0x0004)
          ..writeUint16(0x0002)
          ..writeUint16(0x0000)
          ..writeUint64(64 * 1024 * 1024 * 1024)
          ..writeUint64(32 * 1024 * 1024 * 1024)
          ..writeUint32(0)
          ..writePtpString('SD')
          ..writePtpString('');
        return PtpCommandResult(
          responseCode: PtpResponseCodes.ok,
          params: const [],
          data: w.toBytes(),
        );
      case PtpOpcodes.getObjectHandles:
        return PtpCommandResult(
          responseCode: PtpResponseCodes.ok,
          params: const [],
          data: (PtpWriter()..writeUint32Array([0x00010001])).toBytes(),
        );
      case PtpOpcodes.getObjectInfo:
        final w = PtpWriter()
          ..writeUint32(0x00010001)
          ..writeUint16(PtpObjectFormats.mov)
          ..writeUint16(0)
          ..writeUint32(0xFFFFFFFF) // >4 GiB sentinel!
          ..writeUint16(0)
          ..writeUint32(0)
          ..writeUint32(0)
          ..writeUint32(0)
          ..writeUint32(3840)
          ..writeUint32(2160)
          ..writeUint32(0)
          ..writeUint32(0)
          ..writeUint16(0)
          ..writeUint32(0)
          ..writeUint32(0)
          ..writePtpString('DSC_5GB.MOV')
          ..writePtpString('20261213T120000')
          ..writePtpString('20261213T120000')
          ..writePtpString('');
        return PtpCommandResult(
          responseCode: PtpResponseCodes.ok,
          params: const [],
          data: w.toBytes(),
        );
      case PtpOpcodes.getObjectPropValue:
        propValue64Calls++;
        final w = PtpWriter()..writeUint64(5 * 1024 * 1024 * 1024);
        return PtpCommandResult(
          responseCode: PtpResponseCodes.ok,
          params: const [],
          data: w.toBytes(),
        );
      default:
        return PtpCommandResult(
          responseCode: PtpResponseCodes.operationNotSupported,
          params: const [],
          data: Uint8List(0),
        );
    }
  }

  @override
  Future<PtpCommandResult> sendCommandStreaming(
    int opcode, {
    List<int> params = const [],
    Uint8List? dataOut,
    required DataChunkHandler onDataChunk,
    CancelToken? cancelToken,
    Duration timeout = const Duration(seconds: 120),
  }) async {
    if (opcode == PtpOpcodes.getPartialObject) {
      partial32Calls++;
      final off = params[1];
      final maxBytes = params[2];
      // Reject 4 MiB only on chunk 2 (offset > 0) to verify mid-stream step-down!
      if (off > 0 && maxBytes > 1024 * 1024) {
        return PtpCommandResult(
          responseCode: PtpResponseCodes.incompleteTransfer,
          params: const [],
          data: Uint8List(0),
        );
      }
      if (off > 0 && maxBytes <= 1024 * 1024) {
        sawMidStreamStepDownTo1MiB = true;
      }
      await onDataChunk(Uint8List(maxBytes), maxBytes);
      return PtpCommandResult(
        responseCode: PtpResponseCodes.ok,
        params: [maxBytes],
        data: Uint8List(0),
      );
    }
    return sendCommand(opcode, params: params, dataOut: dataOut, timeout: timeout);
  }
}

class _Nikon64BitEdgeTransport implements PtpTransport {
  bool _connected = false;
  int nikonSizeCalls = 0;
  List<int>? lastNikonExParams;

  @override
  bool get isConnected => _connected;

  @override
  String get transportLabel => 'Nikon 64-bit fake';

  @override
  Stream<PtpEvent> get events => const Stream<PtpEvent>.empty();

  @override
  Future<void> connect() async => _connected = true;

  @override
  Future<void> disconnect() async => _connected = false;

  @override
  Future<PtpCommandResult> sendCommand(
    int opcode, {
    List<int> params = const [],
    Uint8List? dataOut,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    switch (opcode) {
      case PtpOpcodes.getDeviceInfo:
        final w = PtpWriter()
          ..writeUint16(100)
          ..writeUint32(0)
          ..writeUint16(100)
          ..writePtpString('')
          ..writeUint16(0)
          ..writeUint16Array([
            PtpOpcodes.getDeviceInfo,
            PtpOpcodes.openSession,
            PtpOpcodes.getStorageIds,
            PtpOpcodes.getStorageInfo,
            PtpOpcodes.getObjectHandles,
            PtpOpcodes.getObjectInfo,
            PtpOpcodes.getPartialObject,
            PtpOpcodes.nikonGetObjectSize,
            PtpOpcodes.nikonGetPartialObjectEx,
          ])
          ..writeUint16Array(const [])
          ..writeUint16Array(const [])
          ..writeUint16Array(const [])
          ..writeUint16Array(const [])
          ..writePtpString('Nikon')
          ..writePtpString('Z 5')
          ..writePtpString('1.50')
          ..writePtpString('8002847');
        return PtpCommandResult(
          responseCode: PtpResponseCodes.ok,
          params: const [],
          data: w.toBytes(),
        );
      case PtpOpcodes.openSession:
      case PtpOpcodes.closeSession:
        return PtpCommandResult(
          responseCode: PtpResponseCodes.ok,
          params: const [],
          data: Uint8List(0),
        );
      case PtpOpcodes.getStorageIds:
        return PtpCommandResult(
          responseCode: PtpResponseCodes.ok,
          params: const [],
          data: (PtpWriter()..writeUint32Array([0x00010001])).toBytes(),
        );
      case PtpOpcodes.getStorageInfo:
        final w = PtpWriter()
          ..writeUint16(0x0004)
          ..writeUint16(0x0002)
          ..writeUint16(0x0000)
          ..writeUint64(64 * 1024 * 1024 * 1024)
          ..writeUint64(32 * 1024 * 1024 * 1024)
          ..writeUint32(0)
          ..writePtpString('SD')
          ..writePtpString('');
        return PtpCommandResult(
          responseCode: PtpResponseCodes.ok,
          params: const [],
          data: w.toBytes(),
        );
      case PtpOpcodes.getObjectHandles:
        return PtpCommandResult(
          responseCode: PtpResponseCodes.ok,
          params: const [],
          data: (PtpWriter()..writeUint32Array([0x00010001])).toBytes(),
        );
      case PtpOpcodes.getObjectInfo:
        final w = PtpWriter()
          ..writeUint32(0x00010001)
          ..writeUint16(PtpObjectFormats.mov)
          ..writeUint16(0)
          ..writeUint32(0xFFFFFFFF)
          ..writeUint16(0)
          ..writeUint32(0)
          ..writeUint32(0)
          ..writeUint32(0)
          ..writeUint32(3840)
          ..writeUint32(2160)
          ..writeUint32(0)
          ..writeUint32(0)
          ..writeUint16(0)
          ..writeUint32(0)
          ..writeUint32(0)
          ..writePtpString('DSC_5GB.MOV')
          ..writePtpString('20261213T120000')
          ..writePtpString('20261213T120000')
          ..writePtpString('');
        return PtpCommandResult(
          responseCode: PtpResponseCodes.ok,
          params: const [],
          data: w.toBytes(),
        );
      case PtpOpcodes.getObjectPropValue:
        // Simulate body rejecting 0x9803 so engine falls back to Nikon 0x9421!
        return PtpCommandResult(
          responseCode: PtpResponseCodes.operationNotSupported,
          params: const [],
          data: Uint8List(0),
        );
      case PtpOpcodes.nikonGetObjectSize:
        nikonSizeCalls++;
        final w = PtpWriter()..writeUint64(5 * 1024 * 1024 * 1024);
        return PtpCommandResult(
          responseCode: PtpResponseCodes.ok,
          params: const [],
          data: w.toBytes(),
        );
      default:
        return PtpCommandResult(
          responseCode: PtpResponseCodes.operationNotSupported,
          params: const [],
          data: Uint8List(0),
        );
    }
  }

  @override
  Future<PtpCommandResult> sendCommandStreaming(
    int opcode, {
    List<int> params = const [],
    Uint8List? dataOut,
    required DataChunkHandler onDataChunk,
    CancelToken? cancelToken,
    Duration timeout = const Duration(seconds: 120),
  }) async {
    if (opcode == PtpOpcodes.nikonGetPartialObjectEx) {
      lastNikonExParams = List<int>.from(params);
      final maxBytes = params[3];
      await onDataChunk(Uint8List(maxBytes), maxBytes);
      return PtpCommandResult(
        responseCode: PtpResponseCodes.ok,
        params: [maxBytes, 0],
        data: Uint8List(0),
      );
    }
    return sendCommand(opcode, params: params, dataOut: dataOut, timeout: timeout);
  }
}
