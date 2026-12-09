import 'dart:io';
import 'dart:typed_data';

import 'package:shutterdrop_native/shutterdrop_native.dart';

Future<Directory?> _resolveRootCacheDir() async {
  try {
    final nativeTemp = await ShutterDropNative.instance.getTempDirectory();
    if (nativeTemp == null || nativeTemp.trim().isEmpty) {
      return null;
    }
    final base = Directory(nativeTemp.trim());
    final dir = Directory('${base.path}${Platform.pathSeparator}guest_drop');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  } catch (_) {
    return null;
  }
}

String _safeFileName(String raw) {
  final cleaned = raw.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_').trim();
  if (cleaned.isEmpty || cleaned == '.' || cleaned == '..') {
    return 'photo.jpg';
  }
  return cleaned;
}

Future<String?> writeGuestDropSessionFile({
  required String sessionId,
  required String filename,
  required Uint8List bytes,
}) async {
  try {
    final root = await _resolveRootCacheDir();
    if (root == null) return null;
    final sessionDir = Directory(
      '${root.path}${Platform.pathSeparator}${_safeFileName(sessionId)}',
    );
    if (!await sessionDir.exists()) {
      await sessionDir.create(recursive: true);
    }
    final file = File(
      '${sessionDir.path}${Platform.pathSeparator}${_safeFileName(filename)}',
    );
    await file.writeAsBytes(bytes, flush: true);
    return file.path;
  } catch (_) {
    return null;
  }
}

Future<void> deleteGuestDropSessionDir(String? sessionId) async {
  if (sessionId == null || sessionId.trim().isEmpty) return;
  try {
    final root = await _resolveRootCacheDir();
    if (root == null) return;
    final sessionDir = Directory(
      '${root.path}${Platform.pathSeparator}${_safeFileName(sessionId)}',
    );
    if (await sessionDir.exists()) {
      await sessionDir.delete(recursive: true);
    }
  } catch (_) {}
}

Future<void> pruneStaleGuestDropSessionDirs() async {
  try {
    final root = await _resolveRootCacheDir();
    if (root == null || !await root.exists()) return;
    final cutoff = DateTime.now().subtract(const Duration(hours: 2));
    await for (final entity in root.list()) {
      try {
        final stat = await entity.stat();
        if (stat.modified.isBefore(cutoff)) {
          await entity.delete(recursive: true);
        }
      } catch (_) {}
    }
  } catch (_) {}
}
