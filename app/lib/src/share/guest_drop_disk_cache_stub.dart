import 'dart:typed_data';

Future<String?> writeGuestDropSessionFile({
  required String sessionId,
  required String filename,
  required Uint8List bytes,
}) async =>
    null;

Future<void> deleteGuestDropSessionDir(String? sessionId) async {}

Future<void> pruneStaleGuestDropSessionDirs() async {}
