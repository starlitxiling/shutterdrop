import 'package:camera_core/camera_core.dart';

import 'canon/canon_r5_driver.dart';
import 'ftp/ftp_push_session.dart';
import 'fujifilm/fujifilm_xt5_driver.dart';
import 'hasselblad/hasselblad_driver.dart';
import 'nikon/nikon_driver.dart';
import 'sony/sony_a7rv_driver.dart';

/// Unified brand simulator factory for Web, mobile tests, and offline demos.
Future<CameraSession> createSimulatorSession(
  CameraBrand brand, {
  bool compactPayloads = true,
}) {
  return switch (brand) {
    CameraBrand.hasselblad =>
      createHasselbladSimulatorSession(compactPayloads: compactPayloads),
    CameraBrand.sony =>
      createSonySimulatorSession(compactPayloads: compactPayloads),
    CameraBrand.nikon =>
      createNikonSimulatorSession(compactPayloads: compactPayloads),
    CameraBrand.canon =>
      createCanonSimulatorSession(compactPayloads: compactPayloads),
    CameraBrand.fujifilm =>
      createFujifilmSimulatorSession(compactPayloads: compactPayloads),
    CameraBrand.generic =>
      Future<CameraSession>.value(FtpPushSession()),
  };
}
