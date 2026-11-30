import 'package:camera_core/camera_core.dart';

import '../common/in_memory_ptp_transport.dart';
import '../common/ptp_camera_session.dart';
import '../common/virtual_camera_catalog.dart';

VirtualCameraCatalog buildNikonZ5Catalog({bool compactPayloads = true}) {
  return VirtualCameraCatalog(
    brand: CameraBrand.nikon,
    manufacturer: 'Nikon Corporation',
    model: 'NIKON Z 5',
    firmwareVersion: '1.40',
    serialNumber: 'Z5-SIM-2026',
    supportsNikonLargeThumb: true,
    compactPayloads: compactPayloads,
    storages: const [
      PtpStorageInfo(
        storageId: CameraProtocolConstants.slot1StorageId,
        storageType: 0x0004,
        filesystemType: 0x0002,
        accessCapability: 0x0000,
        maxCapacityBytes: 128 * 1024 * 1024 * 1024,
        freeSpaceBytes: 94 * 1024 * 1024 * 1024,
        freeSpaceInImages: 3120,
        storageDescription: 'SD 卡槽 1 (RAW+MOV)',
        volumeLabel: 'NIKON_Z5_S1',
      ),
      PtpStorageInfo(
        storageId: CameraProtocolConstants.slot2StorageId,
        storageType: 0x0004,
        filesystemType: 0x0002,
        accessCapability: 0x0000,
        maxCapacityBytes: 64 * 1024 * 1024 * 1024,
        freeSpaceBytes: 51 * 1024 * 1024 * 1024,
        freeSpaceInImages: 4850,
        storageDescription: 'SD 卡槽 2 (JPEG 备份)',
        volumeLabel: 'NIKON_Z5_S2',
      ),
    ],
    specs: const [
      VirtualMediaSpec(
        handle: 0x29190001,
        storageId: CameraProtocolConstants.slot1StorageId,
        filename: 'DSC_0401.NEF',
        formatCode: PtpObjectFormats.tiffEp,
        compactBytes: 380 * 1024,
        fullBytes: 2 * 1024 * 1024,
        width: 6016,
        height: 4016,
        seed: 0,
        minutesOffset: 0,
        exif: CameraExifInfo(
          make: 'NIKON CORPORATION',
          model: 'NIKON Z 5',
          lensModel: 'NIKKOR Z 24-70mm f/4 S',
          focalLength: '35mm',
          aperture: 'f/4',
          shutterSpeed: '1/640s',
          iso: 100,
        ),
      ),
      VirtualMediaSpec(
        handle: 0x29190002,
        storageId: CameraProtocolConstants.slot1StorageId,
        filename: 'DSC_0401.JPG',
        formatCode: PtpObjectFormats.jpeg,
        compactBytes: 120 * 1024,
        fullBytes: 512 * 1024,
        width: 6016,
        height: 4016,
        seed: 0,
        minutesOffset: 0,
        exif: CameraExifInfo(
          make: 'NIKON CORPORATION',
          model: 'NIKON Z 5',
          lensModel: 'NIKKOR Z 24-70mm f/4 S',
          focalLength: '35mm',
          aperture: 'f/4',
          shutterSpeed: '1/640s',
          iso: 100,
        ),
      ),
      VirtualMediaSpec(
        handle: 0x29190003,
        storageId: CameraProtocolConstants.slot1StorageId,
        filename: 'DSC_0402.NEF',
        formatCode: PtpObjectFormats.tiffEp,
        compactBytes: 420 * 1024,
        fullBytes: 2 * 1024 * 1024,
        width: 6016,
        height: 4016,
        seed: 2,
        minutesOffset: 8,
        exif: CameraExifInfo(
          make: 'NIKON CORPORATION',
          model: 'NIKON Z 5',
          lensModel: 'NIKKOR Z 50mm f/1.8 S',
          focalLength: '50mm',
          aperture: 'f/1.8',
          shutterSpeed: '1/1250s',
          iso: 200,
        ),
      ),
      VirtualMediaSpec(
        handle: 0x29190004,
        storageId: CameraProtocolConstants.slot1StorageId,
        filename: 'DSC_0404.MOV',
        formatCode: PtpObjectFormats.mov,
        compactBytes: 560 * 1024,
        fullBytes: 3 * 1024 * 1024,
        width: 3840,
        height: 2160,
        seed: 4,
        minutesOffset: 15,
        exif: CameraExifInfo(
          make: 'NIKON CORPORATION',
          model: 'NIKON Z 5',
          lensModel: 'NIKKOR Z 50mm f/1.8 S',
          focalLength: '50mm',
          aperture: 'f/2',
          shutterSpeed: '1/120s',
          iso: 400,
        ),
      ),
      VirtualMediaSpec(
        handle: 0x29200001,
        storageId: CameraProtocolConstants.slot2StorageId,
        filename: 'DSC_0406_BKP.JPG',
        formatCode: PtpObjectFormats.jpeg,
        compactBytes: 150 * 1024,
        fullBytes: 620 * 1024,
        width: 6016,
        height: 4016,
        seed: 5,
        minutesOffset: 26,
        exif: CameraExifInfo(
          make: 'NIKON CORPORATION',
          model: 'NIKON Z 5',
          lensModel: 'NIKKOR Z 85mm f/1.8 S',
          focalLength: '85mm',
          aperture: 'f/1.8',
          shutterSpeed: '1/1600s',
          iso: 100,
        ),
      ),
    ],
  );
}

PtpCameraSession createNikonPtpIpSession(
  PtpTransport transport, {
  CameraConnectionKind connectionKind = CameraConnectionKind.wifiPtpIp,
  VirtualCameraCatalog? virtualCatalog,
}) {
  return PtpCameraSession(
    engine: PtpEngine(
      transport,
      largePreviewOpcode: PtpOpcodes.nikonGetLargeThumb,
    ),
    brand: CameraBrand.nikon,
    connectionKind: connectionKind,
    virtualCatalog: virtualCatalog,
    fallbackModel: 'Nikon Z 5',
    capabilities: const CameraCapabilities(
      supportsMultiStorage: true,
      supportsLargePreview: true,
      supportsResumableDownload: true,
      supportsBleGps: true,
      supportsRawEmbeddedPreview: true,
      supports64BitObjects: true,
    ),
  );
}

Future<PtpCameraSession> createNikonSimulatorSession({
  bool compactPayloads = true,
}) async {
  final catalog = buildNikonZ5Catalog(compactPayloads: compactPayloads);
  final session = createNikonPtpIpSession(
    InMemoryPtpTransport(
      catalog: catalog,
      transportLabel: 'Nikon Z 5 虚拟相机 (PTP/IP + BLE)',
    ),
    connectionKind: CameraConnectionKind.simulator,
    virtualCatalog: catalog,
  );
  await session.connect();
  return session;
}
