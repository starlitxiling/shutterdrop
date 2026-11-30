import 'package:camera_core/camera_core.dart';

import '../common/ptp_camera_session.dart';
import '../common/virtual_camera_catalog.dart';

/// Fujifilm Wi-Fi PTP/IP (TCP port 55740) driver helper.
PtpCameraSession createFujifilmPtpIpSession(
  PtpTransport transport, {
  CameraConnectionKind connectionKind = CameraConnectionKind.wifiPtpIp,
  VirtualCameraCatalog? virtualCatalog,
}) {
  return PtpCameraSession(
    engine: PtpEngine(transport, largePreviewOpcode: null),
    brand: CameraBrand.fujifilm,
    connectionKind: connectionKind,
    virtualCatalog: virtualCatalog,
    fallbackModel: 'FUJIFILM X-T5',
    capabilities: const CameraCapabilities(
      supportsMultiStorage: true,
      supportsLargePreview: true,
      supportsResumableDownload: false,
      supportsBleGps: false,
      supportsRawEmbeddedPreview: true,
      supports64BitObjects: false,
    ),
  );
}
