import 'package:flutter_test/flutter_test.dart';
import 'package:zbridge_native/zbridge_native.dart';

void main() {
  test('NativeUsbMediaEntry parses platform map cleanly', () {
    final entry = NativeUsbMediaEntry.fromMap({
      'handle': 0x29190001,
      'storageId': 0x00010001,
      'filename': 'DSC_0401.NEF',
      'formatCode': 0x3800,
      'sizeBytes': 24567890,
      'width': 6016,
      'height': 4016,
    });
    expect(entry.handle, 0x29190001);
    expect(entry.filename, 'DSC_0401.NEF');
    expect(entry.sizeBytes, 24567890);
  });

  test('PlatformCapabilities webFallback reports safe false flags', () {
    expect(PlatformCapabilities.webFallback.platform, 'web');
    expect(PlatformCapabilities.webFallback.supportsUsbHostPtp, isFalse);
    expect(PlatformCapabilities.webFallback.supportsBleGatt, isFalse);
  });
}
