import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:camera_core/camera_core.dart';

class FtpPushEntry {
  const FtpPushEntry({
    required this.item,
    required this.payloadBytes,
    required this.previewJpegBytes,
  });

  final CameraMediaItem item;
  final Uint8List payloadBytes;
  final Uint8List previewJpegBytes;
}

/// Brand-agnostic camera FTP Push Receiver session (`CameraSession`).
///
/// Works live with [FtpPushReceiverServer] on IO platforms (Sony α7R V / α7 IV /
/// Nikon Z8 / Canon R5 built-in FTP upload over 5GHz Wi-Fi) and supports
/// [simulateCameraPush] on Web and offline tests.
class FtpPushSession implements CameraSession {
  FtpPushSession({
    this.listenHost = '0.0.0.0',
    this.listenPort = CameraProtocolConstants.defaultFtpPort,
    this.username = 'shutter',
    this.password = 'drop',
    this.connectionKind = CameraConnectionKind.ftpReceiver,
    Future<void> Function()? onStopServer,
  }) : _onStopServer = onStopServer;

  final String listenHost;
  final int listenPort;
  final String username;
  final String password;
  @override
  final CameraConnectionKind connectionKind;
  final Future<void> Function()? _onStopServer;

  final StreamController<CameraSessionEvent> _events =
      StreamController<CameraSessionEvent>.broadcast();
  final List<FtpPushEntry> _entries = [];
  bool _connected = true;
  CameraBrand _latestSenderBrand = CameraBrand.sony;
  int _counter = 1;

  @override
  CameraBrand get brand => _latestSenderBrand;

  @override
  String get cameraModel => 'FTP 极速接收端 (:$listenPort)';

  @override
  String get transportLabel => 'FTP Push · $listenHost:$listenPort';

  @override
  CameraCapabilities get capabilities => const CameraCapabilities(
        supportsMultiStorage: false,
        supportsLargePreview: true,
        supportsResumableDownload: false,
        supportsBleGps: false,
        supportsLivePush: true,
        supportsRawEmbeddedPreview: true,
        supports64BitObjects: true,
      );

  @override
  bool get isConnected => _connected;

  @override
  Stream<CameraSessionEvent> get events => _events.stream;

  Future<CameraMediaItem> ingestUploadedBytes({
    required String filename,
    required Uint8List bytes,
    CameraBrand senderBrand = CameraBrand.generic,
  }) async {
    _latestSenderBrand = senderBrand == CameraBrand.generic
        ? _inferBrandFromFilename(filename)
        : senderBrand;
    final extracted = RawPreviewExtractor.extract(bytes, filename: filename);
    final kind = CameraMediaItem.classifyMediaKind(filename);
    final id = 'ftp:${_counter++}:$filename';
    final item = CameraMediaItem(
      id: id,
      storageId: 'ftp:inbox',
      storageLabel: 'FTP 实时收件箱',
      filename: filename,
      mediaKind: kind,
      formatTag: CameraMediaItem.extractFormatTag(filename, kind),
      sizeBytes: bytes.length,
      width: 6000,
      height: 4000,
      captureDate: extracted?.exif?.dateTaken ?? DateTime.now(),
      exif: extracted?.exif,
    );

    final preview = extracted?.jpegBytes ??
        JpegFixtureGenerator.generateSceneJpeg(
          seed: _counter,
          width: 320,
          height: 240,
        );

    _entries.insert(
      0,
      FtpPushEntry(
        item: item,
        payloadBytes: bytes,
        previewJpegBytes: preview,
      ),
    );
    if (!_events.isClosed) {
      _events.add(MediaAddedEvent(item: item, mediaId: item.id));
    }
    return item;
  }

  /// Generates a realistic camera upload from the given brand for offline/Web demos.
  Future<CameraMediaItem> simulateCameraPush({
    CameraBrand senderBrand = CameraBrand.sony,
  }) async {
    final idx = 9000 + _counter;
    final seed = _counter % 6;
    final (String filename, CameraExifInfo exif, Uint8List payload) =
        switch (senderBrand) {
      CameraBrand.hasselblad => (
          'B000$idx.3FR',
          const CameraExifInfo(
            make: 'HASSELBLAD',
            model: 'X2D 100C',
            lensModel: 'XCD 55V f/2.5',
            focalLength: '55mm',
            aperture: 'f/2.5',
            shutterSpeed: '1/1000s',
            iso: 64,
          ),
          JpegFixtureGenerator.generateTiffRawFixture(
            seed: seed,
            totalBytes: 360 * 1024,
            exif: const CameraExifInfo(
              make: 'HASSELBLAD',
              model: 'X2D 100C',
              lensModel: 'XCD 55V f/2.5',
              focalLength: '55mm',
              aperture: 'f/2.5',
              shutterSpeed: '1/1000s',
              iso: 64,
            ),
          ),
        ),
      CameraBrand.nikon => (
          'DSC_$idx.JPG',
          const CameraExifInfo(
            make: 'NIKON CORPORATION',
            model: 'NIKON Z 5',
            lensModel: 'NIKKOR Z 50mm f/1.8 S',
            focalLength: '50mm',
            aperture: 'f/1.8',
            shutterSpeed: '1/1250s',
            iso: 100,
          ),
          JpegFixtureGenerator.generateSceneJpeg(
            seed: seed,
            width: 360,
            height: 270,
            targetMinBytes: 180 * 1024,
            exif: const CameraExifInfo(
              make: 'NIKON CORPORATION',
              model: 'NIKON Z 5',
              lensModel: 'NIKKOR Z 50mm f/1.8 S',
              focalLength: '50mm',
              aperture: 'f/1.8',
              shutterSpeed: '1/1250s',
              iso: 100,
            ),
          ),
        ),
      CameraBrand.canon => (
          'IMG_$idx.JPG',
          const CameraExifInfo(
            make: 'Canon',
            model: 'Canon EOS R5',
            lensModel: 'RF 50mm F1.2L USM',
            focalLength: '50mm',
            aperture: 'f/1.2',
            shutterSpeed: '1/2000s',
            iso: 100,
          ),
          JpegFixtureGenerator.generateSceneJpeg(
            seed: seed,
            width: 360,
            height: 270,
            targetMinBytes: 190 * 1024,
            exif: const CameraExifInfo(
              make: 'Canon',
              model: 'Canon EOS R5',
              lensModel: 'RF 50mm F1.2L USM',
              focalLength: '50mm',
              aperture: 'f/1.2',
              shutterSpeed: '1/2000s',
              iso: 100,
            ),
          ),
        ),
      CameraBrand.fujifilm => (
          'DSCF$idx.JPG',
          const CameraExifInfo(
            make: 'FUJIFILM',
            model: 'X-T5',
            lensModel: 'XF 23mm F1.4 R LM WR',
            focalLength: '23mm',
            aperture: 'f/1.4',
            shutterSpeed: '1/800s',
            iso: 160,
          ),
          JpegFixtureGenerator.generateSceneJpeg(
            seed: seed,
            width: 360,
            height: 270,
            targetMinBytes: 170 * 1024,
            exif: const CameraExifInfo(
              make: 'FUJIFILM',
              model: 'X-T5',
              lensModel: 'XF 23mm F1.4 R LM WR',
              focalLength: '23mm',
              aperture: 'f/1.4',
              shutterSpeed: '1/800s',
              iso: 160,
            ),
          ),
        ),
      CameraBrand.sony || CameraBrand.generic => (
          'DSC0$idx.JPG',
          const CameraExifInfo(
            make: 'SONY',
            model: 'ILCE-7RM5',
            lensModel: 'FE 35mm F1.4 GM',
            focalLength: '35mm',
            aperture: 'f/1.4',
            shutterSpeed: '1/1600s',
            iso: 100,
          ),
          JpegFixtureGenerator.generateSceneJpeg(
            seed: seed,
            width: 360,
            height: 270,
            targetMinBytes: 185 * 1024,
            exif: const CameraExifInfo(
              make: 'SONY',
              model: 'ILCE-7RM5',
              lensModel: 'FE 35mm F1.4 GM',
              focalLength: '35mm',
              aperture: 'f/1.4',
              shutterSpeed: '1/1600s',
              iso: 100,
            ),
          ),
        ),
    };

    // Ensure lint doesn't flag unused exif variable if embedded inside payload.
    assert(exif.model != null);
    return ingestUploadedBytes(
      filename: filename,
      bytes: payload,
      senderBrand: senderBrand,
    );
  }

  static CameraBrand _inferBrandFromFilename(String filename) {
    final upper = filename.toUpperCase();
    if (upper.endsWith('.3FR') || upper.endsWith('.FFF') || upper.startsWith('B00')) {
      return CameraBrand.hasselblad;
    }
    if (upper.endsWith('.ARW') || upper.startsWith('DSC0')) {
      return CameraBrand.sony;
    }
    if (upper.endsWith('.NEF') || upper.startsWith('DSC_')) {
      return CameraBrand.nikon;
    }
    if (upper.endsWith('.CR3') || upper.endsWith('.CR2') || upper.startsWith('IMG_')) {
      return CameraBrand.canon;
    }
    if (upper.endsWith('.RAF') || upper.startsWith('DSCF')) {
      return CameraBrand.fujifilm;
    }
    return CameraBrand.sony;
  }

  @override
  Future<List<CameraStorage>> listStorages() async => const [
        CameraStorage(id: 'ftp:inbox', label: 'FTP 实时收件箱', slotIndex: 1),
      ];

  @override
  Future<List<CameraMediaItem>> listMedia({
    String? storageId,
    int offset = 0,
    int limit = 120,
  }) async {
    if (offset >= _entries.length) return const [];
    final end = math.min(offset + limit, _entries.length);
    return _entries
        .sublist(offset, end)
        .map((e) => e.item)
        .toList(growable: false);
  }

  @override
  Future<Uint8List?> getThumbnail(String mediaId) async {
    return _entries.where((e) => e.item.id == mediaId).firstOrNull?.previewJpegBytes;
  }

  @override
  Future<Uint8List?> getLargePreview(String mediaId) => getThumbnail(mediaId);

  @override
  Future<void> downloadMedia(
    String mediaId, {
    required FutureOr<void> Function(Uint8List chunk) onChunk,
    void Function(TransferProgress progress)? onProgress,
    CancelToken? cancelToken,
  }) async {
    final entry = _entries.where((e) => e.item.id == mediaId).firstOrNull;
    if (entry == null) {
      throw StateError('FTP entry not found: $mediaId');
    }
    final sw = Stopwatch()..start();
    const chunkSize = 64 * 1024;
    final bytes = entry.payloadBytes;
    var received = 0;
    for (var off = 0; off < bytes.length; off += chunkSize) {
      if (cancelToken?.isCancelled == true) {
        throw StateError('Cancelled');
      }
      final end = math.min(off + chunkSize, bytes.length);
      final slice = Uint8List.sublistView(bytes, off, end);
      await onChunk(slice);
      received += slice.length;
      final elapsed = sw.elapsedMicroseconds / 1e6;
      onProgress?.call(
        TransferProgress(
          bytesReceived: received,
          totalBytes: bytes.length,
          bytesPerSecond: elapsed > 0 ? received / elapsed : 0.0,
        ),
      );
    }
  }

  @override
  Future<void> disconnect() async {
    _connected = false;
    await _onStopServer?.call();
    if (!_events.isClosed) {
      await _events.close();
    }
  }
}
