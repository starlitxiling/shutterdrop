import 'package:camera_core/camera_core.dart';

import '../common/in_memory_ptp_transport.dart';
import '../common/ptp_camera_session.dart';
import '../common/virtual_camera_catalog.dart';
import 'fujifilm_ptpip_session.dart';

VirtualCameraCatalog buildFujifilmXT5Catalog({bool compactPayloads = true}) {
  return VirtualCameraCatalog(
    brand: CameraBrand.fujifilm,
    manufacturer: 'FUJIFILM',
    model: 'X-T5',
    firmwareVersion: '4.10',
    serialNumber: 'FUJI-XT5-001',
    compactPayloads: compactPayloads,
    storages: const [
      PtpStorageInfo(
        storageId: CameraProtocolConstants.slot1StorageId,
        storageType: 0x0004,
        filesystemType: 0x0002,
        accessCapability: 0x0000,
        maxCapacityBytes: 128 * 1024 * 1024 * 1024,
        freeSpaceBytes: 88 * 1024 * 1024 * 1024,
        freeSpaceInImages: 2950,
        storageDescription: 'SD 卡槽 1 (RAF)',
        volumeLabel: 'FUJI_S1',
      ),
      PtpStorageInfo(
        storageId: CameraProtocolConstants.slot2StorageId,
        storageType: 0x0004,
        filesystemType: 0x0002,
        accessCapability: 0x0000,
        maxCapacityBytes: 64 * 1024 * 1024 * 1024,
        freeSpaceBytes: 42 * 1024 * 1024 * 1024,
        freeSpaceInImages: 4100,
        storageDescription: 'SD 卡槽 2 (胶片模拟 JPG)',
        volumeLabel: 'FUJI_S2',
      ),
    ],
    specs: const [
      VirtualMediaSpec(
        handle: 0x46010001,
        storageId: CameraProtocolConstants.slot1StorageId,
        filename: 'DSCF3104.RAF',
        formatCode: PtpObjectFormats.raf,
        compactBytes: 430 * 1024,
        fullBytes: 3 * 1024 * 1024,
        width: 7728,
        height: 5152,
        seed: 4,
        minutesOffset: 6,
        exif: CameraExifInfo(
          make: 'FUJIFILM',
          model: 'X-T5',
          lensModel: 'XF 23mm F1.4 R LM WR',
          focalLength: '23mm',
          aperture: 'f/1.4',
          shutterSpeed: '1/1000s',
          iso: 160,
        ),
      ),
      VirtualMediaSpec(
        handle: 0x46020001,
        storageId: CameraProtocolConstants.slot2StorageId,
        filename: 'DSCF3104.JPG',
        formatCode: PtpObjectFormats.jpeg,
        compactBytes: 140 * 1024,
        fullBytes: 580 * 1024,
        width: 7728,
        height: 5152,
        seed: 4,
        minutesOffset: 6,
        exif: CameraExifInfo(
          make: 'FUJIFILM',
          model: 'X-T5',
          lensModel: 'XF 23mm F1.4 R LM WR',
          focalLength: '23mm',
          aperture: 'f/1.4',
          shutterSpeed: '1/1000s',
          iso: 160,
        ),
      ),
      VirtualMediaSpec(
        handle: 0x46020002,
        storageId: CameraProtocolConstants.slot2StorageId,
        filename: 'DSCF3108.JPG',
        formatCode: PtpObjectFormats.jpeg,
        compactBytes: 155 * 1024,
        fullBytes: 640 * 1024,
        width: 7728,
        height: 5152,
        seed: 1,
        minutesOffset: 22,
        exif: CameraExifInfo(
          make: 'FUJIFILM',
          model: 'X-T5',
          lensModel: 'XF 56mm F1.2 R WR',
          focalLength: '56mm',
          aperture: 'f/1.2',
          shutterSpeed: '1/2500s',
          iso: 125,
        ),
      ),
    ],
  );
}

Future<PtpCameraSession> createFujifilmSimulatorSession({
  bool compactPayloads = true,
}) async {
  final catalog = buildFujifilmXT5Catalog(compactPayloads: compactPayloads);
  final session = createFujifilmPtpIpSession(
    InMemoryPtpTransport(
      catalog: catalog,
      transportLabel: 'Fujifilm X-T5 虚拟相机 (55740 PTP/IP + .RAF)',
    ),
    connectionKind: CameraConnectionKind.simulator,
    virtualCatalog: catalog,
  );
  await session.connect();
  return session;
}
