# ShutterDrop Architecture

## 1. Four-Layer Hardware Abstraction

```text
+------------------------------------------------------------------------+
|  Layer 4: app/ (Flutter UI, Controllers & EXIF Watermark Studio)       |
|  Connect (by transport mode) | Gallery (picks/RAW) | Transfers & Share |
+------------------------------------+-----------------------------------+
                                     | talks only to CameraSession
         +---------------------------+---------------------------+
         v                                                       v
packages/camera_core + camera_drivers               packages/shutterdrop_native
- CameraSession / CameraCapabilities                - Android (Kotlin):
- Hasselblad (1TB SSD, .3FR/.FFF)                     * UsbPtpProtocol (64-bit)
- Sony (HTTP JSON-RPC + RFC 959 FTP Push)             * NativeShareHelper (FileProvider)
- Nikon (PTP/IP 15740 + BLE 0xDE00)                   * MediaStoreSaver / WifiNetworkBinder
- Canon (CCAPI HTTP REST + .CR3)                      * BleGattManager + ForegroundService
- Fujifilm (PTP/IP 55740 + .RAF)                    - iOS (Swift):
- Pure-Dart ExifParser & RawPreviewExtractor          * ImageCaptureUsbBridge (ICCameraDevice)
                                                      * NativeShareSheet (UIActivityVC)
                                                      * PhotoLibrarySaver / CoreBluetooth
```

### Web-Safe Isolation
- `package:camera_core/camera_core.dart` and `package:camera_drivers/camera_drivers.dart` have **zero `dart:io` imports** and use `dart2js`-safe 32-bit split arithmetic for 64-bit PTP integers (`PtpReader.readUint64` / `PtpWriter.writeUint64`).
- Socket, HTTP server, and RFC 959 FTP server implementations reside exclusively in `io.dart` entrypoints.

---

## 2. Performance & Sharing Optimizations

| Stage | Bottleneck | ShutterDrop Optimization |
| :--- | :--- | :--- |
| Large RAW Preview | Downloading 200 MB `.3FR` / `.ARW` to preview | Pure-Dart `RawPreviewExtractor` pulls embedded JPEG + EXIF directly (`0x90C4`, `PRVW`, `FUJIFILMCCD-RAW`, TIFF IFD) |
| Large RAW Transfer | Holding 200 MB files in Dart `Uint8List` | Chunked streaming directly to disk (`IOSink` / Android `FileOutputStream` / iOS `ICCameraDevice`) |
| Wireless Push | Proprietary Wi-Fi encryption (Sony/Canon/Nikon) | Built-in RFC 959 FTP Push receiver (`FtpPushReceiverServer`) for 5GHz full-speed auto-push |
| Brand Switching | Brand conditionals scattered in UI | Single `CameraSession` interface + capability flags (`CameraCapabilities`) |
| Color Grading & Cross-Brand Mixing | Brand color styles locked to specific camera bodies | `NikonNp3Parser` + `XmpPresetParser` + `BuiltInFilterPresets` across all 5 brands (`Nature by Links`, Fuji `Classic Neg`, Sony `FL`, Hasselblad `XPan`, Canon Portrait) with automatic `CrossBrandColorProfile` source-cast neutralization |
| Stranger / Portrait Sharing | Adding WeChat & compressed transfers | Embedded `dart:io` HTTP Guest Drop server + ISO 18004 QR (`QrCodeMatrix`) + optional Cloudflare Worker 5G relay |
| Power-Off Transfer Speed | SnapBridge falls back to slow BLE 2MP pushes when powered off | `PowerOffWakeupCatalog` sends BLE wake pulse -> promotes directly to 5GHz Wi-Fi TCP (`PTP/IP`, `HTTP`, `CCAPI`) + 1-tap `远程休眠` teardown |
| Release APK Size | Unstripped `libflutter.so` DWARF bloat (`~165 MB`) | `aarch64-linux-gnu-strip --strip-debug` + R8 `isMinifyEnabled`/`isShrinkResources` + compressed JNI + `--split-debug-info` |

---

## 3. Native Bridge Channel Contract (`dev.shutterdrop.app`)

- **MethodChannel**: `dev.shutterdrop.app/camera`
  - `getCapabilities`
  - `listUsbCameras`, `openUsbSession`, `closeUsbSession`, `usbListStorages`, `usbListMedia`, `usbGetThumbnail`, `usbGetLargePreview`, `usbDownloadToFile`
  - `bindToCameraWifi`, `unbindCameraWifi`, `getLocalIpAddress`, `saveToGallery`, `shareFile`
  - `bleStartScan`, `bleStopScan`, `bleConnect`, `bleDisconnect`, `bleWriteCharacteristic`, `bleReadCharacteristic`, `bleSetGpsSyncEnabled`, `bleTriggerWifiWakeup`
  - `pickTextFile`, `pickBinaryFile`, `getTempDirectory`, `getStringList`, `setStringList`
- **EventChannel**: `dev.shutterdrop.app/events`
  - `usb_attached`, `usb_detached`, `usb_transfer_progress`
  - `ble_device_found`, `ble_state`, `ble_gatt_log`, `location_update`
