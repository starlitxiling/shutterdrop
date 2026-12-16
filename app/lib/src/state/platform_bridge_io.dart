import 'dart:async';
import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:camera_core/camera_core.dart';
import 'package:camera_drivers/io.dart';
import 'package:flutter/foundation.dart';
import 'package:shutterdrop_native/shutterdrop_native.dart';

enum WifiProtocol {
  nikonPtpIp(
    label: 'Nikon PTP/IP',
    defaultHost: '192.168.1.1',
    defaultPort: CameraProtocolConstants.defaultPtpIpPort,
    brand: CameraBrand.nikon,
  ),
  canonCcapi(
    label: 'Canon CCAPI',
    defaultHost: '192.168.1.2',
    defaultPort: CameraProtocolConstants.defaultCcapiPort,
    brand: CameraBrand.canon,
  ),
  sonyHttp(
    label: 'Sony HTTP',
    defaultHost: '192.168.122.1',
    defaultPort: CameraProtocolConstants.defaultSonyHttpPort,
    brand: CameraBrand.sony,
  ),
  fujifilmPtpIp(
    label: 'Fujifilm 55740',
    defaultHost: '192.168.0.1',
    defaultPort: CameraProtocolConstants.fujifilmPtpIpPort,
    brand: CameraBrand.fujifilm,
  );

  const WifiProtocol({
    required this.label,
    required this.defaultHost,
    required this.defaultPort,
    required this.brand,
  });

  final String label;
  final String defaultHost;
  final int defaultPort;
  final CameraBrand brand;
}

typedef _PosixWriteNative = ffi.IntPtr Function(
  ffi.Int32 fd,
  ffi.Pointer<ffi.Uint8> buf,
  ffi.Size count,
);
typedef _PosixWriteDart = int Function(
  int fd,
  ffi.Pointer<ffi.Uint8> buf,
  int count,
);
typedef _PosixCloseNative = ffi.Int32 Function(ffi.Int32 fd);
typedef _PosixCloseDart = int Function(int fd);
typedef _MallocNative = ffi.Pointer<ffi.Uint8> Function(ffi.Size size);
typedef _MallocDart = ffi.Pointer<ffi.Uint8> Function(int size);
typedef _FreeNative = ffi.Void Function(ffi.Pointer<ffi.Uint8> ptr);
typedef _FreeDart = void Function(ffi.Pointer<ffi.Uint8> ptr);

bool? _cachedPosixFdSupported;

bool _canUsePosixFdWrite() {
  final cached = _cachedPosixFdSupported;
  if (cached != null) return cached;
  if (!(Platform.isAndroid || Platform.isLinux || Platform.isMacOS)) {
    _cachedPosixFdSupported = false;
    return false;
  }
  try {
    final lib = ffi.DynamicLibrary.process();
    lib.lookupFunction<_PosixWriteNative, _PosixWriteDart>('write');
    lib.lookupFunction<_PosixCloseNative, _PosixCloseDart>('close');
    lib.lookupFunction<_MallocNative, _MallocDart>('malloc');
    lib.lookupFunction<_FreeNative, _FreeDart>('free');
    _cachedPosixFdSupported = true;
    return true;
  } catch (_) {
    _cachedPosixFdSupported = false;
    return false;
  }
}

void _posixFdWriterIsolateEntry(List<Object?> initArgs) {
  final replyPort = initArgs[0] as SendPort;
  final fd = initArgs[1] as int;
  final commandPort = ReceivePort();
  replyPort.send(commandPort.sendPort);

  final lib = ffi.DynamicLibrary.process();
  final posixWrite =
      lib.lookupFunction<_PosixWriteNative, _PosixWriteDart>('write');
  final posixClose =
      lib.lookupFunction<_PosixCloseNative, _PosixCloseDart>('close');
  final cMalloc = lib.lookupFunction<_MallocNative, _MallocDart>('malloc');
  final cFree = lib.lookupFunction<_FreeNative, _FreeDart>('free');

  ffi.Pointer<ffi.Uint8> nativeBuf = ffi.nullptr;
  var nativeBufCap = 0;
  var fdClosed = false;
  String? writeError;

  void closeFdOnce() {
    if (!fdClosed && fd >= 0) {
      fdClosed = true;
      posixClose(fd);
    }
  }

  void freeNativeBuf() {
    if (nativeBuf != ffi.nullptr) {
      cFree(nativeBuf);
      nativeBuf = ffi.nullptr;
      nativeBufCap = 0;
    }
  }

  bool ensureBuf(int requiredSize) {
    if (requiredSize <= nativeBufCap && nativeBuf != ffi.nullptr) return true;
    freeNativeBuf();
    final allocSize = requiredSize < 2 * 1024 * 1024
        ? 2 * 1024 * 1024
        : requiredSize;
    nativeBuf = cMalloc(allocSize);
    if (nativeBuf == ffi.nullptr) {
      nativeBufCap = 0;
      return false;
    }
    nativeBufCap = allocSize;
    return true;
  }

  commandPort.listen((dynamic message) {
    if (message is TransferableTypedData) {
      final bytes = message.materialize().asUint8List();
      final len = bytes.length;
      if (writeError != null || fdClosed) {
        replyPort.send(<Object?>['ack', len, writeError ?? 'Descriptor closed']);
        return;
      }
      if (len == 0) {
        replyPort.send(<Object?>['ack', 0, null]);
        return;
      }
      if (!ensureBuf(len)) {
        writeError = 'Failed to allocate native write buffer ($len B)';
        replyPort.send(<Object?>['ack', len, writeError]);
        return;
      }
      nativeBuf.asTypedList(len).setAll(0, bytes);
      var written = 0;
      var retries = 0;
      while (written < len) {
        final slicePtr =
            ffi.Pointer<ffi.Uint8>.fromAddress(nativeBuf.address + written);
        final n = posixWrite(fd, slicePtr, len - written);
        if (n > 0) {
          written += n;
          retries = 0;
        } else if (n < 0 && retries < 3) {
          retries++;
          sleep(const Duration(milliseconds: 1));
        } else {
          writeError =
              'Direct MediaStore write failed after $written/$len bytes';
          closeFdOnce();
          break;
        }
      }
      replyPort.send(<Object?>['ack', len, writeError]);
    } else if (message == 'finish') {
      closeFdOnce();
      freeNativeBuf();
      replyPort.send(<Object?>['done', writeError]);
      commandPort.close();
    } else if (message == 'abort') {
      closeFdOnce();
      freeNativeBuf();
      replyPort.send(<Object?>['aborted', null]);
      commandPort.close();
    }
  });
}

/// High-throughput file-backed streaming sink with a 2 MiB coalescer and an
/// asynchronous write chain (6 MiB in-flight cap) so camera Wi-Fi downloads
/// and flash writes overlap full-duplex without blocking PTP chunk reads.
class StreamedDiskTarget {
  StreamedDiskTarget._({
    required this.path,
    required File file,
    required RandomAccessFile raf,
    this.initialOffset = 0,
  })  : _file = file,
        _raf = raf;

  static const int _flushThresholdBytes = 2 * 1024 * 1024;
  static const int _maxInFlightWriteBytes = 6 * 1024 * 1024;
  static const int _resumeInFlightWriteBytes = 3 * 1024 * 1024;

  final String path;
  final int initialOffset;
  final File _file;
  final RandomAccessFile _raf;
  final BytesBuilder _pending = BytesBuilder(copy: false);
  Future<void> _writeChain = Future<void>.value();
  int _inFlightWriteBytes = 0;
  Completer<void>? _backpressureWaiter;
  Object? _writeError;
  StackTrace? _writeErrorStack;
  bool _closed = false;
  bool _aborted = false;

  static Future<StreamedDiskTarget> open({
    required String path,
    required File file,
    int resumeOffset = 0,
  }) async {
    if (resumeOffset > 0 && await file.exists()) {
      final raf = await file.open(mode: FileMode.append);
      await raf.truncate(resumeOffset);
      await raf.setPosition(resumeOffset);
      return StreamedDiskTarget._(
        path: path,
        file: file,
        raf: raf,
        initialOffset: resumeOffset,
      );
    }
    final raf = await file.open(mode: FileMode.write);
    return StreamedDiskTarget._(path: path, file: file, raf: raf);
  }

  void _enqueueWrite(Uint8List data) {
    final len = data.length;
    if (len == 0) return;
    _inFlightWriteBytes += len;
    _writeChain = _writeChain.then((_) async {
      try {
        if (!_aborted && _writeError == null) {
          await _raf.writeFrom(data);
        }
      } catch (e, st) {
        _writeError ??= e;
        _writeErrorStack ??= st;
      } finally {
        _inFlightWriteBytes = (_inFlightWriteBytes - len).clamp(0, 1 << 30);
        final waiter = _backpressureWaiter;
        if (waiter != null &&
            !waiter.isCompleted &&
            _inFlightWriteBytes <= _resumeInFlightWriteBytes) {
          _backpressureWaiter = null;
          waiter.complete();
        }
      }
    });
  }

  Future<void> addChunk(Uint8List chunk) async {
    if (_closed || _aborted || chunk.isEmpty) return;
    if (_writeError != null) {
      Error.throwWithStackTrace(
        _writeError!,
        _writeErrorStack ?? StackTrace.current,
      );
    }
    if (_pending.isEmpty && chunk.length >= _flushThresholdBytes) {
      _enqueueWrite(chunk);
    } else {
      _pending.add(chunk);
      if (_pending.length >= _flushThresholdBytes) {
        _enqueueWrite(_pending.takeBytes());
      }
    }
    if (_inFlightWriteBytes > _maxInFlightWriteBytes) {
      await (_backpressureWaiter ??= Completer<void>()).future;
      if (_writeError != null) {
        Error.throwWithStackTrace(
          _writeError!,
          _writeErrorStack ?? StackTrace.current,
        );
      }
    }
  }

  Future<void> finish() async {
    if (_closed) return;
    _closed = true;
    try {
      if (_pending.isNotEmpty) {
        _enqueueWrite(_pending.takeBytes());
      }
      await _writeChain;
    } finally {
      await _raf.close();
    }
    if (_writeError != null) {
      Error.throwWithStackTrace(
        _writeError!,
        _writeErrorStack ?? StackTrace.current,
      );
    }
  }

  /// Flushes already-received bytes and closes the file WITHOUT deleting it so
  /// an interrupted large-file transfer can resume from disk after reconnect.
  Future<void> pausePreservePartial() async {
    if (_closed) return;
    _closed = true;
    try {
      if (_pending.isNotEmpty) {
        _enqueueWrite(_pending.takeBytes());
      }
      await _writeChain;
      await _raf.flush();
    } catch (_) {
    } finally {
      try {
        await _raf.close();
      } catch (_) {}
    }
  }

  Future<void> abort() async {
    _aborted = true;
    if (!_closed) {
      _closed = true;
      _pending.clear();
      try {
        await _writeChain;
      } catch (_) {}
      try {
        await _raf.close();
      } catch (_) {}
    }
    try {
      if (await _file.exists()) {
        await _file.delete();
      }
    } catch (_) {}
  }
}

/// Zero-copy Android Q+ MediaStore streaming sink that writes directly into a
/// detached `IS_PENDING=1` file descriptor inside a background worker isolate,
/// completely eliminating the `cacheDir -> MediaStore` secondary flash copy for
/// multi-hundred-MB videos and RAWs.
class DirectGalleryStreamTarget {
  DirectGalleryStreamTarget._({
    required this.uri,
    required this.filename,
    required this.isRaw,
    required Isolate isolate,
    required ReceivePort replyPort,
    required SendPort commandPort,
  })  : _isolate = isolate,
        _replyPort = replyPort,
        _commandPort = commandPort;

  static const int _flushThresholdBytes = 2 * 1024 * 1024;
  static const int _maxInFlightWriteBytes = 6 * 1024 * 1024;
  static const int _resumeInFlightWriteBytes = 3 * 1024 * 1024;

  final String uri;
  final String filename;
  final bool isRaw;
  final Isolate _isolate;
  final ReceivePort _replyPort;
  final SendPort _commandPort;
  final BytesBuilder _pending = BytesBuilder(copy: false);

  StreamSubscription<dynamic>? _replySub;
  int _inFlightWriteBytes = 0;
  Completer<void>? _backpressureWaiter;
  Completer<void>? _finishCompleter;
  String? _writeError;
  bool _closed = false;
  bool _aborted = false;

  static Future<DirectGalleryStreamTarget> _spawn({
    required int fd,
    required String uri,
    required String filename,
    required bool isRaw,
  }) async {
    final replyPort = ReceivePort();
    final ready = Completer<SendPort>();
    late final DirectGalleryStreamTarget target;
    final isolate = await Isolate.spawn<List<Object?>>(
      _posixFdWriterIsolateEntry,
      <Object?>[replyPort.sendPort, fd],
      debugName: 'shutterdrop_fd_writer',
    );
    StreamSubscription<dynamic>? sub;
    sub = replyPort.listen((dynamic message) {
      if (message is SendPort && !ready.isCompleted) {
        ready.complete(message);
        return;
      }
      if (message is List && message.isNotEmpty) {
        final kind = message[0];
        if (kind == 'ack') {
          final ackLen = (message[1] as int?) ?? 0;
          final err = message[2] as String?;
          if (err != null) {
            target._writeError ??= err;
          }
          target._inFlightWriteBytes =
              (target._inFlightWriteBytes - ackLen).clamp(0, 1 << 30);
          final bp = target._backpressureWaiter;
          if (bp != null &&
              !bp.isCompleted &&
              (target._inFlightWriteBytes <= _resumeInFlightWriteBytes ||
                  target._writeError != null)) {
            target._backpressureWaiter = null;
            bp.complete();
          }
        } else if (kind == 'done' || kind == 'aborted') {
          final err = message[1] as String?;
          if (err != null) {
            target._writeError ??= err;
          }
          final fin = target._finishCompleter;
          if (fin != null && !fin.isCompleted) {
            fin.complete();
          }
        }
      }
    });
    final SendPort commandPort;
    try {
      commandPort = await ready.future.timeout(const Duration(seconds: 5));
    } catch (_) {
      isolate.kill(priority: Isolate.immediate);
      await sub.cancel();
      replyPort.close();
      rethrow;
    }
    target = DirectGalleryStreamTarget._(
      uri: uri,
      filename: filename,
      isRaw: isRaw,
      isolate: isolate,
      replyPort: replyPort,
      commandPort: commandPort,
    );
    target._replySub = sub;
    return target;
  }

  @visibleForTesting
  static Future<DirectGalleryStreamTarget> fromFdForTesting({
    required int fd,
    required String uri,
    required String filename,
    bool isRaw = false,
  }) =>
      _spawn(fd: fd, uri: uri, filename: filename, isRaw: isRaw);

  void _sendChunkToWorker(Uint8List data) {
    if (data.isEmpty) return;
    _inFlightWriteBytes += data.length;
    _commandPort.send(TransferableTypedData.fromList(<Uint8List>[data]));
  }

  Future<void> addChunk(Uint8List chunk) async {
    if (_closed || _aborted || chunk.isEmpty) return;
    if (_writeError != null) {
      throw FileSystemException(_writeError!, uri);
    }
    if (_pending.isEmpty && chunk.length >= _flushThresholdBytes) {
      _sendChunkToWorker(chunk);
    } else {
      _pending.add(chunk);
      if (_pending.length >= _flushThresholdBytes) {
        _sendChunkToWorker(_pending.takeBytes());
      }
    }
    if (_inFlightWriteBytes > _maxInFlightWriteBytes) {
      await (_backpressureWaiter ??= Completer<void>()).future;
      if (_writeError != null) {
        throw FileSystemException(_writeError!, uri);
      }
    }
  }

  Future<void> finish() async {
    if (_closed) return;
    _closed = true;
    try {
      if (_pending.isNotEmpty) {
        _sendChunkToWorker(_pending.takeBytes());
      }
      _finishCompleter = Completer<void>();
      _commandPort.send('finish');
      await _finishCompleter!.future.timeout(const Duration(seconds: 30));
    } catch (_) {
      _isolate.kill(priority: Isolate.immediate);
      rethrow;
    } finally {
      await _replySub?.cancel();
      _replyPort.close();
    }
    if (_writeError != null) {
      throw FileSystemException(_writeError!, uri);
    }
  }

  Future<String> commitToGallery({int? capturedAtMillis}) async {
    final ok = await ShutterDropNative.instance.commitPendingMediaStoreWrite(
      uri: uri,
      capturedAtMillis: capturedAtMillis,
      isRaw: isRaw,
    );
    if (!ok) {
      throw StateError('写入系统相册失败，请检查手机存储空间与相册权限');
    }
    final kind = CameraMediaItem.classifyMediaKind(filename);
    return switch (kind) {
      MediaKind.raw => 'Download/ShutterDrop',
      MediaKind.video => 'Movies/ShutterDrop',
      MediaKind.jpeg || MediaKind.other => '相册 / ShutterDrop',
    };
  }

  Future<void> abort() async {
    _aborted = true;
    if (!_closed) {
      _closed = true;
      _pending.clear();
      try {
        _finishCompleter = Completer<void>();
        _commandPort.send('abort');
        await _finishCompleter!.future.timeout(const Duration(seconds: 2));
      } catch (_) {
        _isolate.kill(priority: Isolate.immediate);
      } finally {
        await _replySub?.cancel();
        _replyPort.close();
      }
    }
    await ShutterDropNative.instance.abortPendingMediaStoreWrite(uri: uri);
  }
}

Future<CameraSession> connectWifiCameraSession({
  required WifiProtocol protocol,
  required String host,
  required int port,
  String? clientName,
  Uint8List? clientGuid,
}) {
  return switch (protocol) {
    WifiProtocol.nikonPtpIp => connectNikonWifi(
        host: host,
        port: port,
        clientName: clientName,
        clientGuid: clientGuid,
      ),
    WifiProtocol.canonCcapi => connectCanonCcapiWifi(host: host, port: port),
    WifiProtocol.sonyHttp => connectSonyHttpWifi(host: host, port: port),
    WifiProtocol.fujifilmPtpIp => connectFujifilmWifi(
        host: host,
        port: port,
        clientName: clientName,
        clientGuid: clientGuid,
      ),
  };
}

Future<FtpPushSession> startPlatformFtpReceiver({
  int port = CameraProtocolConstants.defaultFtpPort,
}) async {
  final ip = await ShutterDropNative.instance.getLocalIpAddress() ?? '127.0.0.1';
  try {
    final server = FtpPushReceiverServer(
      host: '0.0.0.0',
      port: port,
      advertisedHost: ip,
    );
    return await server.start();
  } catch (_) {
    // Fallback to ephemeral port if privileged/occupied port fails on test host.
    final server = FtpPushReceiverServer(
      host: '127.0.0.1',
      port: 0,
      advertisedHost: ip,
    );
    return server.start();
  }
}

Future<String?> resolveTempFilePath(String filename) async {
  try {
    final nativeDir = await ShutterDropNative.instance.getTempDirectory();
    final basePath =
        (nativeDir != null && nativeDir.isNotEmpty) ? nativeDir : Directory.systemTemp.path;
    return '$basePath/shutterdrop_$filename';
  } catch (_) {
    return null;
  }
}

class ResumablePartHandle {
  const ResumablePartHandle({
    required this.partPath,
    required this.metaPath,
    required this.resumeOffset,
  });

  final String partPath;
  final String metaPath;
  final int resumeOffset;
}

/// Computes a safe page-aligned resume offset by rewinding 64 KiB from the
/// on-disk partial length so torn tail sectors never corrupt `.MOV` `mdat` boxes.
int computeSafeResumeOffset(int existingBytes, int expectedSize) {
  if (existingBytes <= 65536 || expectedSize <= 0) return 0;
  final clamped = existingBytes > expectedSize ? expectedSize : existingBytes;
  if (clamped <= 65536) return 0;
  return (clamped - 65536) & ~4095;
}

Future<Directory?> _resolveResumableDirectory() async {
  try {
    final nativeDir = await ShutterDropNative.instance.getTempDirectory();
    final basePath =
        (nativeDir != null && nativeDir.isNotEmpty) ? nativeDir : Directory.systemTemp.path;
    final dir = Directory('$basePath/resumable');
    await dir.create(recursive: true);
    return dir;
  } catch (_) {
    return null;
  }
}

/// Prepares an isolated `${cacheDir}/resumable/<key>.part` file and verifies
/// the 5-tuple sidecar (`storageId`, `mediaId`, `filename`, `expectedSize`,
/// `captureTimestampSec`) before returning a non-zero [ResumablePartHandle.resumeOffset].
Future<ResumablePartHandle?> prepareResumablePart({
  required String storageId,
  required String mediaId,
  required String filename,
  required int expectedSize,
  int? captureTimestampSec,
}) async {
  final dir = await _resolveResumableDirectory();
  if (dir == null) return null;
  final safeKey = '${storageId}_${mediaId}_${expectedSize}_$filename'
      .replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
  final partPath = '${dir.path}/$safeKey.part';
  final metaPath = '${dir.path}/$safeKey.meta.json';
  final partFile = File(partPath);
  final metaFile = File(metaPath);

  var resumeOffset = 0;
  if (await partFile.exists() && await metaFile.exists()) {
    try {
      final raw = jsonDecode(await metaFile.readAsString());
      if (raw is Map<String, dynamic> &&
          raw['storageId'] == storageId &&
          raw['mediaId'] == mediaId &&
          raw['filename'] == filename &&
          raw['expectedSize'] == expectedSize &&
          raw['captureTimestampSec'] == captureTimestampSec) {
        final len = await partFile.length();
        resumeOffset = computeSafeResumeOffset(len, expectedSize);
        if (resumeOffset > 0) {
          final raf = await partFile.open(mode: FileMode.append);
          try {
            await raf.truncate(resumeOffset);
          } finally {
            await raf.close();
          }
        }
      }
    } catch (_) {
      resumeOffset = 0;
    }
  }

  if (resumeOffset == 0 && await partFile.exists()) {
    try {
      await partFile.delete();
    } catch (_) {}
  }

  final metaJson = jsonEncode(<String, Object?>{
    'storageId': storageId,
    'mediaId': mediaId,
    'filename': filename,
    'expectedSize': expectedSize,
    'captureTimestampSec': captureTimestampSec,
    'updatedAtMs': DateTime.now().millisecondsSinceEpoch,
  });
  await metaFile.writeAsString(metaJson, flush: true);

  return ResumablePartHandle(
    partPath: partPath,
    metaPath: metaPath,
    resumeOffset: resumeOffset,
  );
}

Future<StreamedDiskTarget?> openResumableDiskStreamTarget(
  ResumablePartHandle handle,
) async {
  final file = File(handle.partPath);
  await file.parent.create(recursive: true);
  return StreamedDiskTarget.open(
    path: handle.partPath,
    file: file,
    resumeOffset: handle.resumeOffset,
  );
}

Future<void> deleteResumablePart(ResumablePartHandle? handle) async {
  if (handle == null) return;
  await deleteTempFileSafely(handle.partPath);
  await deleteTempFileSafely(handle.metaPath);
}

Future<void> deleteResumableMetaOnly(ResumablePartHandle? handle) async {
  if (handle == null) return;
  await deleteTempFileSafely(handle.metaPath);
}

/// Cleans stale partial downloads from `${cacheDir}/resumable/` (24h TTL),
/// completely isolated from `cleanupOrphanShutterDropTempFiles` so active/retryable
/// multi-hundred-MB `.part` files are never deleted by the 256 MiB cache cap.
Future<void> cleanupStaleResumableParts({
  Duration maxAge = const Duration(hours: 24),
  Set<String> activePaths = const <String>{},
}) async {
  try {
    final dir = await _resolveResumableDirectory();
    if (dir == null || !await dir.exists()) return;
    final now = DateTime.now();
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is! File) continue;
      if (activePaths.contains(entity.path)) continue;
      try {
        final stat = await entity.stat();
        if (now.difference(stat.modified) > maxAge) {
          await entity.delete();
        }
      } catch (_) {}
    }
  } catch (_) {}
}

Future<int?> getAvailableStorageBytes() async {
  return ShutterDropNative.instance.getAvailableStorageBytes();
}

Future<bool> stampJpegExifMetadata({
  required String filePath,
  String? dateTimeOriginal,
  String? make,
  String? model,
  String? lensModel,
  String? focalLength,
  String? aperture,
  String? shutterSpeed,
  int? iso,
  bool stripGps = false,
}) async {
  return ShutterDropNative.instance.stampJpegExif(
    filePath: filePath,
    dateTimeOriginal: dateTimeOriginal,
    make: make,
    model: model,
    lensModel: lensModel,
    focalLength: focalLength,
    aperture: aperture,
    shutterSpeed: shutterSpeed,
    iso: iso,
    stripGps: stripGps,
  );
}

Future<StreamedDiskTarget?> openDiskStreamTarget(String filename) async {
  final path = await resolveTempFilePath(filename);
  if (path == null) return null;
  final file = File(path);
  await file.parent.create(recursive: true);
  return StreamedDiskTarget.open(path: path, file: file);
}

Future<DirectGalleryStreamTarget?> openDirectGalleryStreamTarget({
  required String filename,
  required String mimeType,
  int? capturedAtMillis,
}) async {
  if (!Platform.isAndroid || !_canUsePosixFdWrite()) {
    return null;
  }
  final pending = await ShutterDropNative.instance.openPendingMediaStoreWrite(
    filename: filename,
    mimeType: mimeType,
    albumName: 'ShutterDrop',
    capturedAtMillis: capturedAtMillis,
  );
  if (pending == null || pending.uri.isEmpty || pending.fd < 0) {
    return null;
  }
  try {
    return await DirectGalleryStreamTarget._spawn(
      fd: pending.fd,
      uri: pending.uri,
      filename: filename,
      isRaw: pending.isRaw,
    );
  } catch (_) {
    try {
      final lib = ffi.DynamicLibrary.process();
      final posixClose =
          lib.lookupFunction<_PosixCloseNative, _PosixCloseDart>('close');
      posixClose(pending.fd);
    } catch (_) {}
    await ShutterDropNative.instance.abortPendingMediaStoreWrite(
      uri: pending.uri,
    );
    return null;
  }
}

/// Removes stale `shutterdrop_*` temporary transfer files from the app cache
/// directory so repeated RAW/JPEG transfers never accumulate gigabytes of
/// orphan files in `context.cacheDir`.
Future<void> cleanupOrphanShutterDropTempFiles({
  Duration maxAge = const Duration(minutes: 30),
  int maxTotalBytes = 256 * 1024 * 1024,
  Set<String> activePaths = const <String>{},
}) async {
  try {
    final nativeDir = await ShutterDropNative.instance.getTempDirectory();
    if (nativeDir == null || nativeDir.trim().isEmpty) return;
    final dir = Directory(nativeDir);
    if (!await dir.exists()) return;
    final now = DateTime.now();
    final entries = <({File file, DateTime modified, int size})>[];
    var totalBytes = 0;

    await for (final entity in dir.list(followLinks: false)) {
      if (entity is! File) continue;
      final normalized = entity.path.replaceAll('\\', '/');
      final name = normalized.split('/').last;
      if (!name.startsWith('shutterdrop_')) continue;
      if (activePaths.contains(entity.path)) continue;
      try {
        final stat = await entity.stat();
        if (now.difference(stat.modified) > maxAge) {
          await entity.delete();
        } else {
          entries.add((file: entity, modified: stat.modified, size: stat.size));
          totalBytes += stat.size;
        }
      } catch (_) {}
    }

    if (totalBytes > maxTotalBytes && entries.isNotEmpty) {
      entries.sort((a, b) => a.modified.compareTo(b.modified));
      for (final entry in entries) {
        if (totalBytes <= maxTotalBytes) break;
        try {
          await entry.file.delete();
          totalBytes -= entry.size;
        } catch (_) {}
      }
    }
  } catch (_) {
    // Best-effort cache hygiene.
  }
}

Future<void> deleteTempFileSafely(String? path) async {
  final trimmed = path?.trim() ?? '';
  if (trimmed.isEmpty) return;
  try {
    final file = File(trimmed);
    if (await file.exists()) {
      await file.delete();
    }
  } catch (_) {}
}

Future<Uint8List?> readLocalFileBytes(String path) async {
  final trimmed = path.trim();
  if (trimmed.isEmpty) return null;
  final file = File(trimmed);
  if (!await file.exists()) return null;
  return file.readAsBytes();
}

Future<int?> getLocalFileSize(String path) async {
  final trimmed = path.trim();
  if (trimmed.isEmpty) return null;
  final file = File(trimmed);
  if (!await file.exists()) return null;
  return file.length();
}

Future<void> deleteLocalPickedTempFileIfOwned(String path) async {
  final trimmed = path.trim();
  if (trimmed.isEmpty) return;
  final normalized = trimmed.replaceAll('\\', '/');
  if (!normalized.contains('/picked_raw/')) return;
  try {
    final file = File(trimmed);
    if (await file.exists()) {
      await file.delete();
    }
  } catch (_) {
    // Best-effort temp file cleanup on disconnect.
  }
}

Future<void> streamFileInChunks(
  String path, {
  required FutureOr<void> Function(Uint8List chunk) onChunk,
  CancelToken? cancelToken,
}) async {
  final file = File(path);
  await for (final chunk in file.openRead()) {
    if (cancelToken?.isCancelled == true) {
      throw StateError('Cancelled');
    }
    await onChunk(Uint8List.fromList(chunk));
  }
}

Future<String> publishFileToGallery({
  required String filePath,
  required String filename,
  required String mimeType,
  int? capturedAtMillis,
  bool deleteSourceOnSuccess = false,
  bool deleteSourceOnFailure = true,
}) async {
  final saved = await ShutterDropNative.instance.saveToGalleryOrNull(
    filePath: filePath,
    filename: filename,
    mimeType: mimeType,
    albumName: 'ShutterDrop',
    capturedAtMillis: capturedAtMillis,
  );
  if (saved == null) {
    // No native plugin registered (desktop / pure-Dart test fallback).
    return '本地文件已落盘 ($filename)';
  }
  if (!saved) {
    if (deleteSourceOnFailure) {
      await deleteTempFileSafely(filePath);
    }
    throw StateError('写入系统相册失败，请检查手机存储空间与相册权限');
  }
  if (deleteSourceOnSuccess) {
    await deleteTempFileSafely(filePath);
  }
  final kind = CameraMediaItem.classifyMediaKind(filename);
  return switch (kind) {
    MediaKind.raw => 'Download/ShutterDrop',
    MediaKind.video => 'Movies/ShutterDrop',
    MediaKind.jpeg || MediaKind.other => '相册 / ShutterDrop',
  };
}

Future<String> saveAndShareMediaBytes({
  required Uint8List bytes,
  required String filename,
  required String mimeType,
  String? shareText,
}) async {
  if (bytes.isEmpty) {
    throw ArgumentError.value(
      bytes,
      'bytes',
      'Cannot save or share empty (0 B) media bytes for $filename',
    );
  }
  final path = await resolveTempFilePath(filename);
  if (path == null) {
    return '已生成分享图 (${bytes.length} B)';
  }
  final file = File(path);
  await file.parent.create(recursive: true);
  await file.writeAsBytes(bytes, flush: true);

  await ShutterDropNative.instance.saveToGallery(
    filePath: file.path,
    filename: filename,
    mimeType: mimeType,
    albumName: 'ShutterDrop',
  );
  final shared = await ShutterDropNative.instance.shareFile(
    filePath: file.path,
    mimeType: mimeType,
    text: shareText,
  );
  return shared ? '已调起系统分享：$filename' : '已保存到本地：$filename';
}
