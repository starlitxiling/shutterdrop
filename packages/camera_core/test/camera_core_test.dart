import 'dart:typed_data';

import 'package:camera_core/camera_core.dart';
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
}
