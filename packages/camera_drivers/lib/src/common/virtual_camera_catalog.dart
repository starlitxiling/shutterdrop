import 'dart:typed_data';

import 'package:camera_core/camera_core.dart';

class VirtualMediaSpec {
  const VirtualMediaSpec({
    required this.handle,
    required this.storageId,
    required this.filename,
    required this.formatCode,
    required this.compactBytes,
    required this.fullBytes,
    required this.width,
    required this.height,
    required this.seed,
    required this.minutesOffset,
    required this.exif,
  });

  final int handle;
  final int storageId;
  final String filename;
  final int formatCode;
  final int compactBytes;
  final int fullBytes;
  final int width;
  final int height;
  final int seed;
  final int minutesOffset;
  final CameraExifInfo exif;
}

class VirtualCameraObject {
  VirtualCameraObject({
    required this.handle,
    required this.ptpStorageId,
    required this.formatCode,
    required this.item,
    required this.thumbBytes,
    required this.largeThumbBytes,
    required this.payloadBytes,
  });

  final int handle;
  final int ptpStorageId;
  final int formatCode;
  final CameraMediaItem item;
  final Uint8List thumbBytes;
  final Uint8List largeThumbBytes;
  final Uint8List payloadBytes;
}

/// Shared multi-brand virtual media catalog used by in-memory simulators,
/// TCP PTP/IP servers, Canon CCAPI HTTP server, and Sony HTTP server.
class VirtualCameraCatalog {
  VirtualCameraCatalog({
    required this.brand,
    required this.manufacturer,
    required this.model,
    required this.firmwareVersion,
    required this.serialNumber,
    required this.storages,
    required List<VirtualMediaSpec> specs,
    this.vendorExtensionId = 0x0000000A,
    this.vendorExtensionDesc = 'PTP Extensions',
    this.supportsNikonLargeThumb = false,
    bool compactPayloads = true,
  }) {
    final baseTime = DateTime(2026, 11, 29, 16, 40, 0);
    final storageMap = {
      for (final s in storages) s.storageId: s.displayLabel,
    };

    for (final s in specs) {
      final size = compactPayloads ? s.compactBytes : s.fullBytes;
      final captured = baseTime.add(Duration(minutes: s.minutesOffset));
      final exifWithDate = CameraExifInfo(
        make: s.exif.make ?? manufacturer,
        model: s.exif.model ?? model,
        lensModel: s.exif.lensModel,
        focalLength: s.exif.focalLength,
        aperture: s.exif.aperture,
        shutterSpeed: s.exif.shutterSpeed,
        iso: s.exif.iso,
        dateTaken: s.exif.dateTaken ?? captured,
      );

      final thumb = JpegFixtureGenerator.generateSceneJpeg(
        seed: s.seed,
        width: 160,
        height: 120,
        exif: exifWithDate,
      );
      final largeThumb = JpegFixtureGenerator.generateSceneJpeg(
        seed: s.seed,
        width: 360,
        height: 270,
        exif: exifWithDate,
      );

      final lower = s.filename.toLowerCase();
      final Uint8List payload;
      if (lower.endsWith('.jpg') ||
          lower.endsWith('.jpeg') ||
          lower.endsWith('.hif')) {
        payload = JpegFixtureGenerator.generateSceneJpeg(
          seed: s.seed,
          width: 360,
          height: 270,
          targetMinBytes: size,
          exif: exifWithDate,
        );
      } else if (lower.endsWith('.mov') || lower.endsWith('.mp4')) {
        payload = JpegFixtureGenerator.generateVideoFixture(
          seed: s.seed,
          totalBytes: size,
        );
      } else if (lower.endsWith('.cr3')) {
        payload = JpegFixtureGenerator.generateCr3Fixture(
          seed: s.seed,
          totalBytes: size,
          exif: exifWithDate,
        );
      } else if (lower.endsWith('.raf')) {
        payload = JpegFixtureGenerator.generateRafFixture(
          seed: s.seed,
          totalBytes: size,
          exif: exifWithDate,
        );
      } else {
        payload = JpegFixtureGenerator.generateTiffRawFixture(
          seed: s.seed,
          totalBytes: size,
          exif: exifWithDate,
        );
      }

      final kind = CameraMediaItem.classifyMediaKind(s.filename, s.formatCode);
      final item = CameraMediaItem(
        id: PtpEngine.formatHandleId(s.handle),
        storageId: PtpEngine.formatStorageId(s.storageId),
        storageLabel: storageMap[s.storageId] ?? '存储槽 1',
        filename: s.filename,
        mediaKind: kind,
        formatTag: CameraMediaItem.extractFormatTag(s.filename, kind),
        sizeBytes: payload.length,
        width: s.width,
        height: s.height,
        captureDate: captured,
        exif: exifWithDate,
      );

      _objects[s.handle] = VirtualCameraObject(
        handle: s.handle,
        ptpStorageId: s.storageId,
        formatCode: s.formatCode,
        item: item,
        thumbBytes: thumb,
        largeThumbBytes: largeThumb,
        payloadBytes: payload,
      );
    }
  }

  final CameraBrand brand;
  final String manufacturer;
  final String model;
  final String firmwareVersion;
  final String serialNumber;
  final List<PtpStorageInfo> storages;
  final int vendorExtensionId;
  final String vendorExtensionDesc;
  final bool supportsNikonLargeThumb;

  final Map<int, VirtualCameraObject> _objects = {};

  List<VirtualCameraObject> get objects =>
      _objects.values.toList(growable: false);

  PtpDeviceInfo buildDeviceInfo({
    bool supportsPropList = true,
    bool supportsLargeThumb = true,
  }) {
    final ops = <int>[
      PtpOpcodes.getDeviceInfo,
      PtpOpcodes.openSession,
      PtpOpcodes.closeSession,
      PtpOpcodes.getStorageIds,
      PtpOpcodes.getStorageInfo,
      PtpOpcodes.getNumObjects,
      PtpOpcodes.getObjectHandles,
      PtpOpcodes.getObjectInfo,
      PtpOpcodes.getObject,
      PtpOpcodes.getThumb,
      PtpOpcodes.getPartialObject,
      PtpOpcodes.getObjectPropValue,
      if (supportsPropList) PtpOpcodes.getObjectPropList,
      if (supportsLargeThumb && supportsNikonLargeThumb)
        PtpOpcodes.nikonGetLargeThumb,
    ];
    return PtpDeviceInfo(
      standardVersion: 100,
      vendorExtensionId: vendorExtensionId,
      vendorExtensionVersion: 100,
      vendorExtensionDesc: vendorExtensionDesc,
      functionalMode: 0,
      operationsSupported: ops,
      eventsSupported: const [
        PtpEventCodes.objectAdded,
        PtpEventCodes.objectRemoved,
        PtpEventCodes.captureComplete,
      ],
      devicePropertiesSupported: const [],
      captureFormats: const [
        PtpObjectFormats.jpeg,
        PtpObjectFormats.tiffEp,
      ],
      imageFormats: const [
        PtpObjectFormats.jpeg,
        PtpObjectFormats.tiffEp,
        PtpObjectFormats.cr3,
        PtpObjectFormats.raf,
        PtpObjectFormats.mov,
        PtpObjectFormats.mp4,
      ],
      manufacturer: manufacturer,
      model: model,
      deviceVersion: firmwareVersion,
      serialNumber: serialNumber,
    );
  }

  List<int> getObjectHandles(int storageId) {
    return _objects.values
        .where(
          (o) =>
              storageId == CameraProtocolConstants.allStorages ||
              o.ptpStorageId == storageId,
        )
        .map((o) => o.handle)
        .toList(growable: false);
  }

  VirtualCameraObject? getObject(int handle) => _objects[handle];

  VirtualCameraObject? getObjectById(String id) {
    try {
      return _objects[PtpEngine.parseHandleId(id)];
    } catch (_) {
      return null;
    }
  }

  Uint8List buildObjectInfoBytes(VirtualCameraObject obj) {
    final item = obj.item;
    final dt = item.captureDate != null
        ? CameraMediaItem.formatPtpDateTime(item.captureDate!)
        : '';
    return PtpObjectInfo(
      storageId: obj.ptpStorageId,
      objectFormat: obj.formatCode,
      protectionStatus: item.isProtected ? 1 : 0,
      objectCompressedSize: item.sizeBytes,
      thumbFormat: PtpObjectFormats.jpeg,
      thumbCompressedSize: obj.thumbBytes.length,
      thumbPixWidth: 160,
      thumbPixHeight: 120,
      imagePixWidth: item.width,
      imagePixHeight: item.height,
      imageBitDepth: 24,
      parentObject: 0,
      associationType: 0,
      associationDesc: 0,
      sequenceNumber: 0,
      filename: item.filename,
      captureDate: dt,
      modificationDate: dt,
      keywords: '',
    ).toPtpBytes();
  }

  Uint8List buildObjectPropListBytes(int targetHandle) {
    final targets = targetHandle == 0xFFFFFFFF
        ? _objects.values.toList(growable: false)
        : [if (_objects[targetHandle] != null) _objects[targetHandle]!];

    final w = PtpWriter(targets.length * 96 + 8);
    w.writeUint32(targets.length * 6);
    for (final obj in targets) {
      final item = obj.item;
      void writeProp(int propCode, int dataType, void Function() writeVal) {
        w.writeUint32(obj.handle);
        w.writeUint16(propCode);
        w.writeUint16(dataType);
        writeVal();
      }

      writeProp(
        PtpObjectPropCodes.storageId,
        PtpDataTypes.uint32,
        () => w.writeUint32(obj.ptpStorageId),
      );
      writeProp(
        PtpObjectPropCodes.objectFormat,
        PtpDataTypes.uint16,
        () => w.writeUint16(obj.formatCode),
      );
      writeProp(
        PtpObjectPropCodes.protectionStatus,
        PtpDataTypes.uint16,
        () => w.writeUint16(item.isProtected ? 1 : 0),
      );
      writeProp(
        PtpObjectPropCodes.objectCompressedSize,
        PtpDataTypes.uint32,
        () => w.writeUint32(item.sizeBytes),
      );
      writeProp(
        PtpObjectPropCodes.objectFileName,
        PtpDataTypes.string,
        () => w.writePtpString(item.filename),
      );
      final dt = item.captureDate != null
          ? CameraMediaItem.formatPtpDateTime(item.captureDate!)
          : '';
      writeProp(
        PtpObjectPropCodes.dateCreated,
        PtpDataTypes.string,
        () => w.writePtpString(dt),
      );
    }
    return w.toBytes();
  }
}
