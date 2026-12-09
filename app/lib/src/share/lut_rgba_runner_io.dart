import 'dart:isolate';
import 'dart:typed_data';

import 'package:camera_core/camera_core.dart';

/// Native IO runner: offloads large (>256 KB RGBA, e.g. 4K 11.2MP = 45 MB RGBA)
/// tetrahedral LUT evaluation to a background [Isolate.run] with zero-copy
/// [TransferableTypedData], eliminating UI thread jank during export & preview.
Future<Uint8List> applyLutToRgbaAsync({
  required Uint8List rgba,
  required CubeLut lut,
  required double intensity,
  List<double>? neutralizeMatrix,
}) async {
  // Small thumbnails/unit tests avoid isolate spawn overhead.
  if (rgba.length < 256 * 1024) {
    if (neutralizeMatrix != null) {
      CrossBrandColorProfile.applyMatrixToRgbaInPlace(rgba, neutralizeMatrix);
    }
    lut.applyToRgbaInPlace(rgba, intensity: intensity);
    return rgba;
  }

  final transferableRgba = TransferableTypedData.fromList(<Uint8List>[rgba]);
  final table = lut.table;
  final size = lut.size;
  final is3d = lut.is3d;
  final domainMin = List<double>.from(lut.domainMin, growable: false);
  final domainMax = List<double>.from(lut.domainMax, growable: false);
  final neutralCopy = neutralizeMatrix != null
      ? List<double>.from(neutralizeMatrix, growable: false)
      : null;

  final resultTransfer = await Isolate.run<TransferableTypedData>(() {
    final pixels = transferableRgba.materialize().asUint8List();
    if (neutralCopy != null) {
      CrossBrandColorProfile.applyMatrixToRgbaInPlace(pixels, neutralCopy);
    }
    CubeLut.applyTableToRgbaInPlace(
      pixels,
      table: table,
      size: size,
      is3d: is3d,
      domainMin: domainMin,
      domainMax: domainMax,
      intensity: intensity,
    );
    return TransferableTypedData.fromList(<Uint8List>[pixels]);
  });

  return resultTransfer.materialize().asUint8List();
}
