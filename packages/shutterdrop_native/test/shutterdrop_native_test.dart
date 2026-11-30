import 'package:flutter_test/flutter_test.dart';
import 'package:shutterdrop_native/shutterdrop_native.dart';

void main() {
  test('NativeUsbMediaEntry and NativeUsbStorage parse platform maps cleanly', () {
    final storage = NativeUsbStorage.fromMap({
      'storageId': 0x00010001,
      'label': '内置 1TB SSD',
      'maxCapacityBytes': 1000 * 1024 * 1024 * 1024,
      'freeSpaceBytes': 720 * 1024 * 1024 * 1024,
    });
    expect(storage.label, '内置 1TB SSD');
    expect(storage.storageId, 0x00010001);

    final entry = NativeUsbMediaEntry.fromMap({
      'handle': 0x48010001,
      'storageId': 0x00010001,
      'filename': 'B000101.3FR',
      'formatCode': 0x3800,
      'sizeBytes': 210456789,
      'width': 11656,
      'height': 8742,
    });
    expect(entry.handle, 0x48010001);
    expect(entry.filename, 'B000101.3FR');
    expect(entry.sizeBytes, 210456789);
  });

  test('PlatformCapabilities webFallback reports safe false flags', () {
    expect(PlatformCapabilities.webFallback.platform, 'web');
    expect(PlatformCapabilities.webFallback.supportsUsbHostPtp, isFalse);
    expect(PlatformCapabilities.webFallback.supportsBleGatt, isFalse);
    expect(PlatformCapabilities.webFallback.supportsNativeShare, isFalse);
  });

  test('PickedTextFile and PickedBinaryFile parse filename and payload safely', () {
    final picked = PickedTextFile.fromMap({
      'filename': 'Tokyo_Film.cube',
      'content': 'LUT_3D_SIZE 2\n0 0 0\n',
    });
    expect(picked.filename, 'Tokyo_Film.cube');
    expect(picked.content, contains('LUT_3D_SIZE 2'));

    final pickedBin = PickedBinaryFile.fromMap({
      'filename': 'Nature_by_Links.NP3',
      'bytes': [0x4E, 0x50, 0x33, 0x00],
    });
    expect(pickedBin.filename, 'Nature_by_Links.NP3');
    expect(pickedBin.bytes, [0x4E, 0x50, 0x33, 0x00]);
  });
}
