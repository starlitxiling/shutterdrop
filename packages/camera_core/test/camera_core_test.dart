import 'dart:async';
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
  });
}

class _FakePropListFallbackTransport implements PtpTransport {
  _FakePropListFallbackTransport({required this.mode});

  final String mode;
  bool _connected = false;
  int getObjectInfoCalls = 0;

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
          PtpOpcodes.getObjectPropList,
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
        final w = PtpWriter()..writeUint32Array([0x00010001]);
        return PtpCommandResult(
          responseCode: PtpResponseCodes.ok,
          params: const [],
          data: w.toBytes(),
        );
      case PtpOpcodes.getObjectPropList:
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
      case PtpOpcodes.getObjectInfo:
        getObjectInfoCalls++;
        final w = PtpWriter()
          ..writeUint32(CameraProtocolConstants.slot1StorageId)
          ..writeUint16(PtpObjectFormats.tiffEp)
          ..writeUint16(0)
          ..writeUint32(31457280)
          ..writeUint16(PtpObjectFormats.jpeg)
          ..writeUint32(0)
          ..writeUint32(160)
          ..writeUint32(120)
          ..writeUint32(6016)
          ..writeUint32(4016)
          ..writeUint32(24)
          ..writeUint32(0)
          ..writeUint16(0)
          ..writeUint32(0)
          ..writeUint32(0)
          ..writePtpString('DSC_0001.NEF')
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
