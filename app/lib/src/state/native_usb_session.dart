import 'dart:async';
import 'dart:typed_data';

import 'package:camera_core/camera_core.dart';
import 'package:shutterdrop_native/shutterdrop_native.dart';

import 'platform_bridge.dart';

/// Unified [CameraSession] backed by Android USB Host / iOS ImageCaptureCore.
class NativeUsbCameraSession implements CameraSession {
  NativeUsbCameraSession({
    required NativeUsbCamera device,
    ShutterDropNative? native,
  })  : _device = device,
        _native = native ?? ShutterDropNative.instance;

  final NativeUsbCamera _device;
  final ShutterDropNative _native;

  bool _connected = false;
  List<CameraStorage> _storages = const [];
  final StreamController<CameraSessionEvent> _events =
      StreamController<CameraSessionEvent>.broadcast();

  @override
  CameraBrand get brand {
    final byVid = CameraBrand.fromVendorId(_device.vendorId);
    if (byVid != CameraBrand.generic) return byVid;
    return CameraBrand.fromManufacturerOrModel(
      '${_device.manufacturerName} ${_device.productName}',
    );
  }

  @override
  String get cameraModel => _device.productName;

  @override
  String get transportLabel => 'USB-C 有线直连';

  @override
  CameraConnectionKind get connectionKind => CameraConnectionKind.usb;

  @override
  CameraCapabilities get capabilities => CameraCapabilities(
        supportsMultiStorage: true,
        supportsLargePreview: true,
        supportsResumableDownload: false,
        supportsBleGps: brand == CameraBrand.nikon,
        supportsRawEmbeddedPreview: true,
        supports64BitObjects: true,
      );

  @override
  bool get isConnected => _connected;

  @override
  Stream<CameraSessionEvent> get events => _events.stream;

  Future<void> connect() async {
    final ok = await _native.openUsbSession(_device.deviceId);
    if (!ok) {
      throw StateError('无法打开 USB-C 相机会话 (${_device.productName})');
    }
    _connected = true;
  }

  @override
  Future<List<CameraStorage>> listStorages() async {
    final nativeStorages = await _native.usbListStorages();
    if (nativeStorages.isNotEmpty) {
      _storages = [
        for (var i = 0; i < nativeStorages.length; i++)
          CameraStorage(
            id: PtpEngine.formatStorageId(nativeStorages[i].storageId),
            label: nativeStorages[i].label,
            maxCapacityBytes: nativeStorages[i].maxCapacityBytes,
            freeSpaceBytes: nativeStorages[i].freeSpaceBytes,
            slotIndex: i + 1,
          ),
      ];
      return _storages;
    }
    return const [
      CameraStorage(id: '0x00010001', label: '相机存储卡 1', slotIndex: 1),
    ];
  }

  @override
  Future<List<CameraMediaItem>> listMedia({
    String? storageId,
    int offset = 0,
    int limit = 120,
  }) async {
    final sidNum = storageId != null
        ? PtpEngine.parseHandleId(storageId)
        : CameraProtocolConstants.allStorages;
    final entries = await _native.usbListMedia(
      storageId: sidNum,
      offset: offset,
      limit: limit,
    );
    final labelMap = {for (final s in _storages) s.id: s.label};
    return entries.map((e) {
      final sidStr = PtpEngine.formatStorageId(e.storageId);
      final kind = CameraMediaItem.classifyMediaKind(e.filename, e.formatCode);
      return CameraMediaItem(
        id: PtpEngine.formatHandleId(e.handle),
        storageId: sidStr,
        storageLabel: labelMap[sidStr] ?? '存储槽 1',
        filename: e.filename,
        mediaKind: kind,
        formatTag: CameraMediaItem.extractFormatTag(e.filename, kind),
        sizeBytes: e.sizeBytes,
        width: e.width,
        height: e.height,
        captureDate: e.captureTimestampMs != null
            ? DateTime.fromMillisecondsSinceEpoch(e.captureTimestampMs!)
            : null,
      );
    }).toList(growable: false);
  }

  @override
  Future<Uint8List?> getThumbnail(String mediaId) async {
    final handle = PtpEngine.parseHandleId(mediaId);
    final bytes = await _native.usbGetThumbnail(handle);
    if (bytes == null) return null;
    return RawPreviewExtractor.extract(bytes)?.jpegBytes ?? bytes;
  }

  @override
  Future<Uint8List?> getLargePreview(String mediaId) async {
    final handle = PtpEngine.parseHandleId(mediaId);
    final bytes = await _native.usbGetLargePreview(handle);
    if (bytes == null) return null;
    return RawPreviewExtractor.extract(bytes)?.jpegBytes ?? bytes;
  }

  Future<bool> downloadDirectlyToFile({
    required String mediaId,
    required String targetPath,
  }) {
    final handle = PtpEngine.parseHandleId(mediaId);
    return _native.usbDownloadToFile(handle: handle, targetPath: targetPath);
  }

  @override
  Future<void> downloadMedia(
    String mediaId, {
    required FutureOr<void> Function(Uint8List chunk) onChunk,
    void Function(TransferProgress progress)? onProgress,
    CancelToken? cancelToken,
  }) async {
    final handle = PtpEngine.parseHandleId(mediaId);
    final tempPath = await resolveTempFilePath('usb_$handle.bin');
    if (tempPath == null) {
      throw StateError('无法在当前平台分配 USB 临时落盘文件');
    }
    final ok = await _native.usbDownloadToFile(
      handle: handle,
      targetPath: tempPath,
    );
    if (!ok) {
      throw StateError('USB 原文件读取失败 ($mediaId)');
    }
    await streamFileInChunks(tempPath, onChunk: onChunk, cancelToken: cancelToken);
  }

  @override
  Future<void> disconnect() async {
    _connected = false;
    await _native.closeUsbSession();
    if (!_events.isClosed) {
      await _events.close();
    }
  }
}
