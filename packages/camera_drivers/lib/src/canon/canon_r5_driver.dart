import 'dart:convert';
import 'dart:typed_data';

import 'package:camera_core/camera_core.dart';

import '../common/virtual_camera_catalog.dart';
import 'canon_ccapi_session.dart';

VirtualCameraCatalog buildCanonR5Catalog({bool compactPayloads = true}) {
  return VirtualCameraCatalog(
    brand: CameraBrand.canon,
    manufacturer: 'Canon',
    model: 'Canon EOS R5',
    firmwareVersion: '2.0.0',
    serialNumber: 'CANON-R5-001',
    compactPayloads: compactPayloads,
    storages: const [
      PtpStorageInfo(
        storageId: CameraProtocolConstants.slot1StorageId,
        storageType: 0x0004,
        filesystemType: 0x0002,
        accessCapability: 0x0000,
        maxCapacityBytes: 256 * 1024 * 1024 * 1024,
        freeSpaceBytes: 178 * 1024 * 1024 * 1024,
        freeSpaceInImages: 2450,
        storageDescription: 'CFexpress 卡槽 1',
        volumeLabel: 'EOS_CFE',
      ),
      PtpStorageInfo(
        storageId: CameraProtocolConstants.slot2StorageId,
        storageType: 0x0004,
        filesystemType: 0x0002,
        accessCapability: 0x0000,
        maxCapacityBytes: 128 * 1024 * 1024 * 1024,
        freeSpaceBytes: 92 * 1024 * 1024 * 1024,
        freeSpaceInImages: 3800,
        storageDescription: 'SD 卡槽 2',
        volumeLabel: 'EOS_SD',
      ),
    ],
    specs: const [
      VirtualMediaSpec(
        handle: 0x43010001,
        storageId: CameraProtocolConstants.slot1StorageId,
        filename: 'IMG_2091.CR3',
        formatCode: PtpObjectFormats.cr3,
        compactBytes: 420 * 1024,
        fullBytes: 3 * 1024 * 1024,
        width: 8192,
        height: 5464,
        seed: 3,
        minutesOffset: 5,
        exif: CameraExifInfo(
          make: 'Canon',
          model: 'Canon EOS R5',
          lensModel: 'RF 50mm F1.2L USM',
          focalLength: '50mm',
          aperture: 'f/1.2',
          shutterSpeed: '1/2000s',
          iso: 100,
        ),
      ),
      VirtualMediaSpec(
        handle: 0x43010002,
        storageId: CameraProtocolConstants.slot1StorageId,
        filename: 'IMG_2091.JPG',
        formatCode: PtpObjectFormats.jpeg,
        compactBytes: 145 * 1024,
        fullBytes: 620 * 1024,
        width: 8192,
        height: 5464,
        seed: 3,
        minutesOffset: 5,
        exif: CameraExifInfo(
          make: 'Canon',
          model: 'Canon EOS R5',
          lensModel: 'RF 50mm F1.2L USM',
          focalLength: '50mm',
          aperture: 'f/1.2',
          shutterSpeed: '1/2000s',
          iso: 100,
        ),
      ),
      VirtualMediaSpec(
        handle: 0x43020001,
        storageId: CameraProtocolConstants.slot2StorageId,
        filename: 'MVI_2092.MP4',
        formatCode: PtpObjectFormats.mp4,
        compactBytes: 510 * 1024,
        fullBytes: 3 * 1024 * 1024,
        width: 3840,
        height: 2160,
        seed: 1,
        minutesOffset: 16,
        exif: CameraExifInfo(
          make: 'Canon',
          model: 'Canon EOS R5',
          lensModel: 'RF 24-70mm F2.8L IS USM',
          focalLength: '35mm',
          aperture: 'f/2.8',
          shutterSpeed: '1/100s',
          iso: 400,
        ),
      ),
    ],
  );
}

({int statusCode, Uint8List body}) handleCanonCcapiMockRequest(
  VirtualCameraCatalog catalog, {
  required String method,
  required Uri uri,
}) {
  final path = uri.path;
  if (method != 'GET') {
    return (
      statusCode: 405,
      body: Uint8List.fromList(utf8.encode('Method Not Allowed')),
    );
  }

  if (path.endsWith('/ccapi/ver100/deviceinformation')) {
    return (
      statusCode: 200,
      body: Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'manufacturer': catalog.manufacturer,
            'productname': catalog.model,
            'firmwareversion': catalog.firmwareVersion,
            'serialnumber': catalog.serialNumber,
          }),
        ),
      ),
    );
  }

  if (path == '/ccapi/ver110/contents') {
    return (
      statusCode: 200,
      body: Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'storagelist': [
              for (final s in catalog.storages)
                {
                  'name': s.displayLabel,
                  'path': '/ccapi/ver110/contents/${s.volumeLabel}',
                },
            ],
          }),
        ),
      ),
    );
  }

  for (final s in catalog.storages) {
    final storagePath = '/ccapi/ver110/contents/${s.volumeLabel}';
    if (path == storagePath) {
      final contents = catalog.objects.reversed
          .where((o) => o.ptpStorageId == s.storageId)
          .map((o) {
            final exif = o.item.exif;
            return {
              'url': '$storagePath/100CANON/${o.item.filename}',
              'filename': o.item.filename,
              'filesize': o.item.sizeBytes,
              'width': o.item.width,
              'height': o.item.height,
              'createdate': o.item.captureDate?.toIso8601String(),
              if (exif != null)
                'exif': {
                  'make': exif.make,
                  'model': exif.model,
                  'lensModel': exif.lensModel,
                  'focalLength': exif.focalLength,
                  'aperture': exif.aperture,
                  'shutterSpeed': exif.shutterSpeed,
                  'iso': exif.iso,
                },
            };
          })
          .toList(growable: false);
      return (
        statusCode: 200,
        body: Uint8List.fromList(utf8.encode(jsonEncode({'contents': contents}))),
      );
    }
  }

  final filename = uri.pathSegments.isNotEmpty ? uri.pathSegments.last : '';
  final obj = catalog.objects
      .where((o) => o.item.filename == filename)
      .firstOrNull;
  if (obj != null) {
    final kind = uri.queryParameters['kind'];
    if (kind == 'thumbnail') {
      return (statusCode: 200, body: obj.thumbBytes);
    }
    if (kind == 'display') {
      return (statusCode: 200, body: obj.largeThumbBytes);
    }
    return (statusCode: 200, body: obj.payloadBytes);
  }

  return (
    statusCode: 404,
    body: Uint8List.fromList(utf8.encode('Not found')),
  );
}

Future<CanonCcapiSession> createCanonSimulatorSession({
  bool compactPayloads = true,
}) async {
  final catalog = buildCanonR5Catalog(compactPayloads: compactPayloads);
  final session = CanonCcapiSession(
    baseUri: Uri.parse('http://canon-r5.local:8080/'),
    connectionKind: CameraConnectionKind.simulator,
    customModel: 'Canon EOS R5',
    customTransportLabel: 'Canon EOS R5 虚拟相机 (CCAPI REST)',
    requestHandler: ({required method, required uri, body}) async =>
        handleCanonCcapiMockRequest(catalog, method: method, uri: uri),
  );
  await session.connect();
  return session;
}
