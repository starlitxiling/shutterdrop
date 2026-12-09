import 'dart:math' as math;

import 'package:camera_core/camera_core.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shutterdrop_app/src/share/photo_filter_engine.dart';
import 'package:shutterdrop_app/src/state/filter_library_controller.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PhotoFilterEngine preview/export consistency & matrix composition', () {
    test('crossBrandMatch scales smoothly with intensity (no 2%->0% color jump)', () {
      final matrixAt2Pct = PhotoFilterEngine.buildComposedColorMatrix(
        BuiltInFilterPresets.hncs,
        0.02,
        sourceCameraBrand: CameraBrand.nikon,
        crossBrandMatch: true,
      );
      expect(matrixAt2Pct, isNotNull);

      for (final (sr, sg, sb) in const [
        (224, 180, 158),
        (50, 180, 90),
        (240, 240, 240),
      ]) {
        final rgba = Uint8List.fromList([sr, sg, sb, 255]);
        CrossBrandColorProfile.applyMatrixToRgbaInPlace(rgba, matrixAt2Pct!);
        final maxDiff = math.max(
          (rgba[0] - sr).abs(),
          math.max((rgba[1] - sg).abs(), (rgba[2] - sb).abs()),
        );
        expect(
          maxDiff,
          lessThanOrEqualTo(3),
          reason: '2% intensity jumped too far on ($sr,$sg,$sb) -> (${rgba[0]},${rgba[1]},${rgba[2]})',
        );
      }
    });

    test('blendColorMatrix short-circuits at 1.0 so monochrome stays strictly neutral gray', () {
      final m = PhotoFilterEngine.blendColorMatrix(
        BuiltInFilterPresets.streetMono.colorMatrix!,
        1.0,
      );
      final rgba = Uint8List.fromList([0, 0, 255, 255]);
      CrossBrandColorProfile.applyMatrixToRgbaInPlace(rgba, m);
      expect(rgba[0], rgba[1]);
      expect(rgba[1], rgba[2]);
    });
  });

  group('FilterLibraryController lightweight Recipe JSON persistence', () {
    test('stores imported .NP3 and .xmp as compact recipeJson and reloads as 33^3 LUTs', () async {
      const channel = MethodChannel('dev.shutterdrop.app/camera');
      final prefsStore = <String, List<String>>{};

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        final args = (call.arguments as Map?) ?? const {};
        if (call.method == 'setStringList') {
          final key = args['key']?.toString() ?? '';
          final values = (args['values'] as List?)?.map((e) => e.toString()).toList() ?? <String>[];
          prefsStore[key] = values;
          return true;
        }
        if (call.method == 'getStringList') {
          final key = args['key']?.toString() ?? '';
          return prefsStore[key] ?? <String>[];
        }
        return null;
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      final ctrl = FilterLibraryController();
      await ctrl.init();
      final np3Preset = await ctrl.importSampleNp3Links();
      final xmpPreset = await ctrl.importSampleXmpCanonPortrait();

      expect(np3Preset, isNotNull);
      expect(xmpPreset, isNotNull);
      expect(np3Preset!.recipe, isNotNull);
      expect(xmpPreset!.recipe, isNotNull);
      expect(np3Preset.lut!.size, 33);
      expect(xmpPreset.lut!.size, 33);

      // Verify compact JSON storage (~400–800 B per recipe, NOT 60 KB baked .cube text!).
      final persisted = prefsStore['shutterdrop_custom_luts_v1'] ?? const <String>[];
      expect(persisted.length, 2);
      for (final item in persisted) {
        expect(item.length, lessThan(2500));
        expect(item, contains('"recipeJson"'));
        expect(item, isNot(contains('"cubeText"')));
      }

      // Reload into a fresh controller and verify 33^3 tetrahedral LUTs restore intact.
      final reloaded = FilterLibraryController();
      await reloaded.init();
      expect(reloaded.customPresets.length, 2);
      expect(reloaded.customPresets[0].recipe, isNotNull);
      expect(reloaded.customPresets[0].lut!.size, 33);
      expect(reloaded.customPresets[1].recipe, isNotNull);
      expect(reloaded.customPresets[1].lut!.size, 33);
    });
  });
}
