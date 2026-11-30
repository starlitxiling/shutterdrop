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
}
