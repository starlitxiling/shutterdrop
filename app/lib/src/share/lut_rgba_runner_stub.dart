import 'dart:typed_data';

import 'package:camera_core/camera_core.dart';

/// Web fallback: applies optional scaled cross-brand matrix + tetrahedral LUT
/// directly in-place on RGBA8888 pixel bytes.
Future<Uint8List> applyLutToRgbaAsync({
  required Uint8List rgba,
  required CubeLut lut,
  required double intensity,
  List<double>? neutralizeMatrix,
}) async {
  if (neutralizeMatrix != null) {
    CrossBrandColorProfile.applyMatrixToRgbaInPlace(rgba, neutralizeMatrix);
  }
  lut.applyToRgbaInPlace(rgba, intensity: intensity);
  return rgba;
}
