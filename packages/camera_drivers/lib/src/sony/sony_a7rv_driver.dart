import 'dart:convert';
import 'dart:typed_data';

import 'package:camera_core/camera_core.dart';

import '../common/virtual_camera_catalog.dart';
import 'sony_http_session.dart';

VirtualCameraCatalog buildSonyA7RVCatalog({bool compactPayloads = true}) {
  return VirtualCameraCatalog(
    brand: CameraBrand.sony,
    manufacturer: 'SONY',
    model: 'ILCE-7RM5 (α7R V)',
    firmwareVersion: '2.02',
    serialNumber: 'SONY-A7RV-001',
    compactPayloads: compactPayloads,
    storages: const [
      PtpStorageInfo(
        storageId: CameraProtocolConstants.slot1StorageId,
        storageType: 0x0004,
        filesystemType: 0x0002,
        accessCapability: 0x0000,
        maxCapacityBytes: 320 * 1024 * 1024 * 1024,
        freeSpaceBytes: 210 * 1024 * 1024 * 1024,
        freeSpaceInImages: 2800,
        storageDescription: 'Slot 1 (CFexpress Type A)',
        volumeLabel: 'SONY_CFE_1',
      ),
      PtpStorageInfo(
        storageId: CameraProtocolConstants.slot2StorageId,
        storageType: 0x0004,
        filesystemType: 0x0002,
        accessCapability: 0x0000,
        maxCapacityBytes: 128 * 1024 * 1024 * 1024,
        freeSpaceBytes: 98 * 1024 * 1024 * 1024,
        freeSpaceInImages: 4100,
        storageDescription: 'Slot 2 (SDXC UHS-II)',
        volumeLabel: 'SONY_SD_2',
      ),
    ],
    specs: const [
      VirtualMediaSpec(
        handle: 0x53010001,
        storageId: CameraProtocolConstants.slot1StorageId,
        filename: 'DSC08812.ARW',
        formatCode: PtpObjectFormats.tiffEp,
        compactBytes: 440 * 1024,
        fullBytes: 3 * 1024 * 1024,
        width: 9504,
        height: 6336,
        seed: 2,
        minutesOffset: 3,
        exif: CameraExifInfo(
          make: 'SONY',
          model: 'ILCE-7RM5',
          lensModel: 'FE 35mm F1.4 GM',
          focalLength: '35mm',
          aperture: 'f/1.4',
          shutterSpeed: '1/1600s',
          iso: 100,
        ),
      ),
      VirtualMediaSpec(
        handle: 0x53010002,
        storageId: CameraProtocolConstants.slot1StorageId,
        filename: 'DSC08812.JPG',
        formatCode: PtpObjectFormats.jpeg,
        compactBytes: 150 * 1024,
        fullBytes: 640 * 1024,
        width: 9504,
        height: 6336,
        seed: 2,
        minutesOffset: 3,
        exif: CameraExifInfo(
          make: 'SONY',
          model: 'ILCE-7RM5',
          lensModel: 'FE 35mm F1.4 GM',
          focalLength: '35mm',
          aperture: 'f/1.4',
          shutterSpeed: '1/1600s',
          iso: 100,
        ),
      ),
      VirtualMediaSpec(
        handle: 0x53010003,
        storageId: CameraProtocolConstants.slot1StorageId,
        filename: 'DSC08815.HIF',
        formatCode: PtpObjectFormats.jpeg,
        compactBytes: 165 * 1024,
        fullBytes: 680 * 1024,
        width: 9504,
        height: 6336,
        seed: 4,
        minutesOffset: 10,
        exif: CameraExifInfo(
          make: 'SONY',
          model: 'ILCE-7RM5',
          lensModel: 'FE 85mm F1.4 GM',
          focalLength: '85mm',
          aperture: 'f/1.4',
          shutterSpeed: '1/2000s',
          iso: 100,
        ),
      ),
      VirtualMediaSpec(
        handle: 0x53020001,
        storageId: CameraProtocolConstants.slot2StorageId,
        filename: 'C0042.MP4',
        formatCode: PtpObjectFormats.mp4,
        compactBytes: 520 * 1024,
        fullBytes: 3 * 1024 * 1024,
        width: 3840,
        height: 2160,
        seed: 0,
        minutesOffset: 14,
        exif: CameraExifInfo(
          make: 'SONY',
          model: 'ILCE-7RM5',
          lensModel: 'FE 24-70mm F2.8 GM II',
          focalLength: '24mm',
          aperture: 'f/2.8',
          shutterSpeed: '1/120s',
          iso: 400,
        ),
      ),
    ],
  );
}

/// Shared Sony HTTP/JSON-RPC router used by both [createSonySimulatorSession]
/// (in-memory) and [SonyHttpSimulatorServer] (`dart:io` HttpServer).
({int statusCode, Uint8List body}) handleSonyMockHttpRequest(
  VirtualCameraCatalog catalog, {
  required String method,
  required Uri uri,
  Uint8List? body,
}) {
  final path = uri.path;
  if (method == 'POST' && path.endsWith('/sony/system')) {
    return (
      statusCode: 200,
      body: Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'id': 1,
            'result': [catalog.model, catalog.firmwareVersion],
          }),
        ),
      ),
    );
  }

  if (method == 'POST' && path.endsWith('/sony/avContent')) {
    final req = jsonDecode(utf8.decode(body ?? Uint8List(0))) as Map<String, dynamic>;
    final rpcMethod = req['method']?.toString() ?? '';
    if (rpcMethod == 'getSchemeList') {
      return (
        statusCode: 200,
        body: Uint8List.fromList(
          utf8.encode(
            jsonEncode({
              'id': 1,
              'result': [
                [
                  for (final s in catalog.storages)
                    {
                      'storageId': PtpEngine.formatStorageId(s.storageId),
                      'label': s.displayLabel,
                    },
                ],
              ],
            }),
          ),
        ),
      );
    }

    if (rpcMethod == 'getContentList') {
      final params = (req['params'] as List?)?.firstOrNull as Map? ?? const {};
      final targetUri = params['uri']?.toString() ?? 'storage:all';
      final items = catalog.objects.reversed
          .where(
            (o) =>
                targetUri == 'storage:all' ||
                o.item.storageId == targetUri,
          )
          .map((o) {
            final exif = o.item.exif;
            return {
              'uri': o.item.id,
              'title': o.item.filename,
              'storageId': o.item.storageId,
              'storageLabel': o.item.storageLabel,
              'fileSize': o.item.sizeBytes,
              'width': o.item.width,
              'height': o.item.height,
              'createdTime': o.item.captureDate?.toIso8601String(),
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
              'content': {
                'thumbnailUrl': '/media/${o.item.id}/thumb.jpg',
                'largeUrl': '/media/${o.item.id}/large.jpg',
                'original': [
                  {'url': '/media/${o.item.id}/original'},
                ],
              },
            };
          })
          .toList(growable: false);

      return (
        statusCode: 200,
        body: Uint8List.fromList(
          utf8.encode(jsonEncode({'id': 1, 'result': [items]})),
        ),
      );
    }
  }

  if (method == 'GET' && path.startsWith('/media/')) {
    final segments = uri.pathSegments;
    if (segments.length >= 3) {
      final id = segments[1];
      final kind = segments[2];
      final obj = catalog.getObjectById(id);
      if (obj != null) {
        if (kind == 'thumb.jpg') {
          return (statusCode: 200, body: obj.thumbBytes);
        }
        if (kind == 'large.jpg') {
          return (statusCode: 200, body: obj.largeThumbBytes);
        }
        if (kind == 'original') {
          return (statusCode: 200, body: obj.payloadBytes);
        }
      }
    }
  }

  return (
    statusCode: 404,
    body: Uint8List.fromList(utf8.encode('Not found')),
  );
}

Future<SonyHttpSession> createSonySimulatorSession({
  bool compactPayloads = true,
}) async {
  final catalog = buildSonyA7RVCatalog(compactPayloads: compactPayloads);
  final session = SonyHttpSession(
    baseUri: Uri.parse('http://sony-a7rv.local:8080/'),
    connectionKind: CameraConnectionKind.simulator,
    customModel: 'Sony ILCE-7RM5 (α7R V)',
    customTransportLabel: 'Sony α7R V 虚拟相机 (HTTP JSON-RPC)',
    requestHandler: ({required method, required uri, body}) async =>
        handleSonyMockHttpRequest(
      catalog,
      method: method,
      uri: uri,
      body: body,
    ),
  );
  await session.connect();
  return session;
}
