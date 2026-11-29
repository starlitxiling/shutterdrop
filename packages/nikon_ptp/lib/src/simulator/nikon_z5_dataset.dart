import 'dart:typed_data';

import '../ptp_buffer.dart';
import '../ptp_constants.dart';
import '../ptp_models.dart';
import 'jpeg_fixture_generator.dart';

class VirtualZ5Object {
  VirtualZ5Object({
    required this.item,
    required this.thumbBytes,
    required this.largeThumbBytes,
    required this.payloadBytes,
  });

  final CameraMediaItem item;
  final Uint8List thumbBytes;
  final Uint8List largeThumbBytes;
  final Uint8List payloadBytes;
}

/// Realistic Nikon Z5 dual-SD virtual catalog for offline dev, tests, and demos.
class NikonZ5Dataset {
  NikonZ5Dataset({
    bool compactPayloads = false,
  }) : storages = const [
          PtpStorageInfo(
            storageId: NikonConstants.z5Slot1StorageId,
            storageType: 0x0004, // Removable RAM
            filesystemType: 0x0002, // Generic hierarchical
            accessCapability: 0x0000, // Read-write
            maxCapacityBytes: 128 * 1024 * 1024 * 1024,
            freeSpaceBytes: 94 * 1024 * 1024 * 1024,
            freeSpaceInImages: 3120,
            storageDescription: 'Slot 1 (SDXC UHS-II RAW+MOV)',
            volumeLabel: 'NIKON_Z5_S1',
          ),
          PtpStorageInfo(
            storageId: NikonConstants.z5Slot2StorageId,
            storageType: 0x0004,
            filesystemType: 0x0002,
            accessCapability: 0x0000,
            maxCapacityBytes: 64 * 1024 * 1024 * 1024,
            freeSpaceBytes: 51 * 1024 * 1024 * 1024,
            freeSpaceInImages: 4850,
            storageDescription: 'Slot 2 (SDXC UHS-II JPEG Backup)',
            volumeLabel: 'NIKON_Z5_S2',
          ),
        ] {
    final baseTime = DateTime(2026, 11, 27, 17, 15, 0);
    // Build 14 realistic Z5 files across Slot 1 (NEF + JPG + MOV) and Slot 2 (JPG).
    final specs = <({
      int handle,
      int storageId,
      String name,
      int format,
      int compactSize,
      int fullSize,
      int width,
      int height,
      int seed,
      int minutesOffset,
    })>[
      (
        handle: 0x29190001,
        storageId: NikonConstants.z5Slot1StorageId,
        name: 'DSC_0401.NEF',
        format: PtpObjectFormats.tiffEp,
        compactSize: 380 * 1024,
        fullSize: 2 * 1024 * 1024,
        width: 6016,
        height: 4016,
        seed: 0,
        minutesOffset: 0,
      ),
      (
        handle: 0x29190002,
        storageId: NikonConstants.z5Slot1StorageId,
        name: 'DSC_0401.JPG',
        format: PtpObjectFormats.jpeg,
        compactSize: 120 * 1024,
        fullSize: 512 * 1024,
        width: 6016,
        height: 4016,
        seed: 0,
        minutesOffset: 0,
      ),
      (
        handle: 0x29190003,
        storageId: NikonConstants.z5Slot1StorageId,
        name: 'DSC_0402.NEF',
        format: PtpObjectFormats.tiffEp,
        compactSize: 410 * 1024,
        fullSize: 2 * 1024 * 1024,
        width: 6016,
        height: 4016,
        seed: 1,
        minutesOffset: 4,
      ),
      (
        handle: 0x29190004,
        storageId: NikonConstants.z5Slot1StorageId,
        name: 'DSC_0402.JPG',
        format: PtpObjectFormats.jpeg,
        compactSize: 115 * 1024,
        fullSize: 480 * 1024,
        width: 6016,
        height: 4016,
        seed: 1,
        minutesOffset: 4,
      ),
      (
        handle: 0x29190005,
        storageId: NikonConstants.z5Slot1StorageId,
        name: 'DSC_0403.NEF',
        format: PtpObjectFormats.tiffEp,
        compactSize: 450 * 1024,
        fullSize: 3 * 1024 * 1024,
        width: 6016,
        height: 4016,
        seed: 2,
        minutesOffset: 9,
      ),
      (
        handle: 0x29190006,
        storageId: NikonConstants.z5Slot1StorageId,
        name: 'DSC_0403.JPG',
        format: PtpObjectFormats.jpeg,
        compactSize: 140 * 1024,
        fullSize: 640 * 1024,
        width: 6016,
        height: 4016,
        seed: 2,
        minutesOffset: 9,
      ),
      (
        handle: 0x29190007,
        storageId: NikonConstants.z5Slot1StorageId,
        name: 'DSC_0404.MOV',
        format: PtpObjectFormats.mov,
        compactSize: 600 * 1024,
        fullSize: 4 * 1024 * 1024,
        width: 3840,
        height: 2160,
        seed: 4,
        minutesOffset: 15,
      ),
      (
        handle: 0x29190008,
        storageId: NikonConstants.z5Slot1StorageId,
        name: 'DSC_0405.NEF',
        format: PtpObjectFormats.tiffEp,
        compactSize: 420 * 1024,
        fullSize: 2 * 1024 * 1024,
        width: 6016,
        height: 4016,
        seed: 3,
        minutesOffset: 22,
      ),
      (
        handle: 0x29190009,
        storageId: NikonConstants.z5Slot1StorageId,
        name: 'DSC_0405.JPG',
        format: PtpObjectFormats.jpeg,
        compactSize: 130 * 1024,
        fullSize: 580 * 1024,
        width: 6016,
        height: 4016,
        seed: 3,
        minutesOffset: 22,
      ),
      (
        handle: 0x2919000A,
        storageId: NikonConstants.z5Slot1StorageId,
        name: 'DSC_0406.JPG',
        format: PtpObjectFormats.jpeg,
        compactSize: 150 * 1024,
        fullSize: 620 * 1024,
        width: 6016,
        height: 4016,
        seed: 5,
        minutesOffset: 30,
      ),
      // Slot 2 JPEG backup mirror
      (
        handle: 0x29200001,
        storageId: NikonConstants.z5Slot2StorageId,
        name: 'DSC_0401_BKP.JPG',
        format: PtpObjectFormats.jpeg,
        compactSize: 120 * 1024,
        fullSize: 512 * 1024,
        width: 6016,
        height: 4016,
        seed: 0,
        minutesOffset: 0,
      ),
      (
        handle: 0x29200002,
        storageId: NikonConstants.z5Slot2StorageId,
        name: 'DSC_0402_BKP.JPG',
        format: PtpObjectFormats.jpeg,
        compactSize: 115 * 1024,
        fullSize: 480 * 1024,
        width: 6016,
        height: 4016,
        seed: 1,
        minutesOffset: 4,
      ),
      (
        handle: 0x29200003,
        storageId: NikonConstants.z5Slot2StorageId,
        name: 'DSC_0403_BKP.JPG',
        format: PtpObjectFormats.jpeg,
        compactSize: 140 * 1024,
        fullSize: 640 * 1024,
        width: 6016,
        height: 4016,
        seed: 2,
        minutesOffset: 9,
      ),
      (
        handle: 0x29200004,
        storageId: NikonConstants.z5Slot2StorageId,
        name: 'DSC_0406_BKP.JPG',
        format: PtpObjectFormats.jpeg,
        compactSize: 150 * 1024,
        fullSize: 620 * 1024,
        width: 6016,
        height: 4016,
        seed: 5,
        minutesOffset: 30,
      ),
    ];

    for (final s in specs) {
      final size = compactPayloads ? s.compactSize : s.fullSize;
      final thumb = JpegFixtureGenerator.generateSceneJpeg(
        seed: s.seed,
        width: 160,
        height: 120,
      );
      final largeThumb = JpegFixtureGenerator.generateSceneJpeg(
        seed: s.seed,
        width: 320,
        height: 240,
      );
      final Uint8List payload;
      if (s.format == PtpObjectFormats.jpeg) {
        payload = JpegFixtureGenerator.generateSceneJpeg(
          seed: s.seed,
          width: 320,
          height: 240,
          targetMinBytes: size,
        );
      } else if (s.format == PtpObjectFormats.mov ||
          s.format == PtpObjectFormats.mp4) {
        payload = JpegFixtureGenerator.generateVideoFixture(
          seed: s.seed,
          totalBytes: size,
        );
      } else {
        payload = JpegFixtureGenerator.generateNefFixture(
          seed: s.seed,
          totalBytes: size,
        );
      }

      final item = CameraMediaItem(
        handle: s.handle,
        storageId: s.storageId,
        filename: s.name,
        formatCode: s.format,
        sizeBytes: payload.length,
        width: s.width,
        height: s.height,
        captureDate: baseTime.add(Duration(minutes: s.minutesOffset)),
      );
      _objects[s.handle] = VirtualZ5Object(
        item: item,
        thumbBytes: thumb,
        largeThumbBytes: largeThumb,
        payloadBytes: payload,
      );
    }
  }

  final List<PtpStorageInfo> storages;
  final Map<int, VirtualZ5Object> _objects = {};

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
      if (supportsPropList) PtpOpcodes.getObjectPropList,
      if (supportsLargeThumb) PtpOpcodes.nikonGetLargeThumb,
    ];
    return PtpDeviceInfo(
      standardVersion: 100,
      vendorExtensionId: 0x0000000A, // Nikon PTP extension
      vendorExtensionVersion: 100,
      vendorExtensionDesc: 'Nikon PTP Extensions',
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
        PtpObjectFormats.mov,
      ],
      manufacturer: 'Nikon Corporation',
      model: 'Z 5',
      deviceVersion: '1.40',
      serialNumber: 'Z5-SIM-2026',
    );
  }

  List<int> getObjectHandles(int storageId) {
    return _objects.values
        .where((o) =>
            storageId == NikonConstants.allStorages ||
            o.item.storageId == storageId)
        .map((o) => o.item.handle)
        .toList(growable: false);
  }

  VirtualZ5Object? getObject(int handle) => _objects[handle];

  Uint8List buildObjectInfoBytes(VirtualZ5Object obj) {
    final item = obj.item;
    final dt = item.captureDate != null
        ? CameraMediaItem.formatPtpDateTime(item.captureDate!)
        : '';
    return PtpObjectInfo(
      storageId: item.storageId,
      objectFormat: item.formatCode,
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
        : [
            if (_objects[targetHandle] != null) _objects[targetHandle]!,
          ];
    // 6 properties per object
    final w = PtpWriter(targets.length * 96 + 8);
    w.writeUint32(targets.length * 6);
    for (final obj in targets) {
      final item = obj.item;
      void writeProp(int propCode, int dataType, void Function() writeVal) {
        w.writeUint32(item.handle);
        w.writeUint16(propCode);
        w.writeUint16(dataType);
        writeVal();
      }

      writeProp(
        PtpObjectPropCodes.storageId,
        PtpDataTypes.uint32,
        () => w.writeUint32(item.storageId),
      );
      writeProp(
        PtpObjectPropCodes.objectFormat,
        PtpDataTypes.uint16,
        () => w.writeUint16(item.formatCode),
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
