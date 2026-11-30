import 'package:camera_core/camera_core.dart';

import '../common/in_memory_ptp_transport.dart';
import '../common/ptp_camera_session.dart';
import '../common/virtual_camera_catalog.dart';

VirtualCameraCatalog buildHasselbladX2DCatalog({bool compactPayloads = true}) {
  return VirtualCameraCatalog(
    brand: CameraBrand.hasselblad,
    manufacturer: 'HASSELBLAD',
    model: 'X2D 100C',
    firmwareVersion: '3.1.0',
    serialNumber: 'HB-X2D-100C-01',
    vendorExtensionId: 0x00000018,
    vendorExtensionDesc: 'Hasselblad MTP / 64-bit SSD',
    compactPayloads: compactPayloads,
    storages: const [
      PtpStorageInfo(
        storageId: CameraProtocolConstants.slot1StorageId,
        storageType: 0x0003, // Fixed RAM / Built-in 1TB SSD
        filesystemType: 0x0002,
        accessCapability: 0x0000,
        maxCapacityBytes: 1000 * 1024 * 1024 * 1024,
        freeSpaceBytes: 742 * 1024 * 1024 * 1024,
        freeSpaceInImages: 3560,
        storageDescription: '内置 1TB SSD',
        volumeLabel: 'X2D_SSD',
      ),
      PtpStorageInfo(
        storageId: CameraProtocolConstants.slot2StorageId,
        storageType: 0x0004,
        filesystemType: 0x0002,
        accessCapability: 0x0000,
        maxCapacityBytes: 512 * 1024 * 1024 * 1024,
        freeSpaceBytes: 410 * 1024 * 1024 * 1024,
        freeSpaceInImages: 1920,
        storageDescription: 'CFexpress Type B',
        volumeLabel: 'X2D_CFB',
      ),
    ],
    specs: const [
      VirtualMediaSpec(
        handle: 0x48010001,
        storageId: CameraProtocolConstants.slot1StorageId,
        filename: 'B000101.3FR',
        formatCode: PtpObjectFormats.tiffEp,
        compactBytes: 480 * 1024,
        fullBytes: 3 * 1024 * 1024,
        width: 11656,
        height: 8742,
        seed: 5,
        minutesOffset: 2,
        exif: CameraExifInfo(
          make: 'HASSELBLAD',
          model: 'X2D 100C',
          lensModel: 'XCD 55V f/2.5',
          focalLength: '55mm',
          aperture: 'f/2.5',
          shutterSpeed: '1/1000s',
          iso: 64,
        ),
      ),
      VirtualMediaSpec(
        handle: 0x48010002,
        storageId: CameraProtocolConstants.slot1StorageId,
        filename: 'B000101.JPG',
        formatCode: PtpObjectFormats.jpeg,
        compactBytes: 180 * 1024,
        fullBytes: 850 * 1024,
        width: 11656,
        height: 8742,
        seed: 5,
        minutesOffset: 2,
        exif: CameraExifInfo(
          make: 'HASSELBLAD',
          model: 'X2D 100C',
          lensModel: 'XCD 55V f/2.5',
          focalLength: '55mm',
          aperture: 'f/2.5',
          shutterSpeed: '1/1000s',
          iso: 64,
        ),
      ),
      VirtualMediaSpec(
        handle: 0x48010003,
        storageId: CameraProtocolConstants.slot1StorageId,
        filename: 'B000102.FFF',
        formatCode: PtpObjectFormats.tiffEp,
        compactBytes: 512 * 1024,
        fullBytes: 3 * 1024 * 1024,
        width: 11656,
        height: 8742,
        seed: 1,
        minutesOffset: 11,
        exif: CameraExifInfo(
          make: 'HASSELBLAD',
          model: 'X2D 100C',
          lensModel: 'XCD 90V f/2.5',
          focalLength: '90mm',
          aperture: 'f/2.5',
          shutterSpeed: '1/500s',
          iso: 64,
        ),
      ),
      VirtualMediaSpec(
        handle: 0x48020001,
        storageId: CameraProtocolConstants.slot2StorageId,
        filename: 'B000103.3FR',
        formatCode: PtpObjectFormats.tiffEp,
        compactBytes: 495 * 1024,
        fullBytes: 3 * 1024 * 1024,
        width: 11656,
        height: 8742,
        seed: 3,
        minutesOffset: 19,
        exif: CameraExifInfo(
          make: 'HASSELBLAD',
          model: 'X2D 100C',
          lensModel: 'XCD 28P f/4',
          focalLength: '28mm',
          aperture: 'f/4',
          shutterSpeed: '1/250s',
          iso: 100,
        ),
      ),
      VirtualMediaSpec(
        handle: 0x48020002,
        storageId: CameraProtocolConstants.slot2StorageId,
        filename: 'B000103.JPG',
        formatCode: PtpObjectFormats.jpeg,
        compactBytes: 170 * 1024,
        fullBytes: 760 * 1024,
        width: 11656,
        height: 8742,
        seed: 3,
        minutesOffset: 19,
        exif: CameraExifInfo(
          make: 'HASSELBLAD',
          model: 'X2D 100C',
          lensModel: 'XCD 28P f/4',
          focalLength: '28mm',
          aperture: 'f/4',
          shutterSpeed: '1/250s',
          iso: 100,
        ),
      ),
    ],
  );
}

Future<PtpCameraSession> createHasselbladSimulatorSession({
  bool compactPayloads = true,
}) async {
  final catalog = buildHasselbladX2DCatalog(compactPayloads: compactPayloads);
  final session = PtpCameraSession(
    engine: PtpEngine(
      InMemoryPtpTransport(
        catalog: catalog,
        transportLabel: 'Hasselblad X2D 100C 虚拟相机 (1TB SSD + .3FR)',
      ),
      largePreviewOpcode: null,
    ),
    brand: CameraBrand.hasselblad,
    connectionKind: CameraConnectionKind.simulator,
    virtualCatalog: catalog,
    fallbackModel: 'Hasselblad X2D 100C',
    capabilities: const CameraCapabilities(
      supportsMultiStorage: true,
      supportsLargePreview: true,
      supportsResumableDownload: false,
      supportsBleGps: false,
      supportsRawEmbeddedPreview: true,
      supports64BitObjects: true,
    ),
  );
  await session.connect();
  return session;
}

/// Extension hook reserved for Phocus Mobile 2 proprietary Wi-Fi transport.
abstract class HasselbladWifiExtensionSlot {
  Future<CameraSession> connectPhocusWifi({
    required String host,
    int port = 9000,
  });
}
