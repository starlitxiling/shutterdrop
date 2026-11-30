# Z-Bridge Architecture

## 1. Cross-Platform Layering

```text
+-------------------------------------------------------------------+
|                         app/ (Flutter UI)                         |
|  Connect Hub  |  Fast Gallery  |  Transfer Queue  |  BLE & GPS    |
+-------------------------------+-----------------------------------+
                                |
        +-----------------------+-----------------------+
        v                                               v
packages/nikon_ptp                              packages/zbridge_native
(Pure Dart + dart:io TCP)                       (Method/Event Channels)
- PtpEngine                                     - Android (Kotlin):
- PtpIpTransport (TCP 15740)                      * UsbPtpProtocol (Class 6)
- NikonBleCodec (0x2006 / 0x2007)                 * WifiNetworkBinder (API 29+)
- InMemoryNikonZ5Transport                        * MediaStoreSaver (IS_PENDING)
- NikonZ5PtpIpServer (TCP Simulator)              * NikonBleManager + FGS
                                                - iOS (Swift):
                                                  * ImageCaptureUsbBridge
                                                  * WifiHotspotHelper (NEHotspot)
                                                  * PhotoLibrarySaver (Photos)
                                                  * NikonCoreBluetoothManager
```

### Why Web-Safe Split in `nikon_ptp`?
- `package:nikon_ptp/nikon_ptp.dart` contains zero `dart:io` imports, enabling Flutter Web compilation and headless browser UI verification alongside Android/iOS/Desktop.
- `package:nikon_ptp/io.dart` exports `PtpIpTransport` and `NikonZ5PtpIpServer` for native Socket targets.

---

## 2. Protocol Optimizations for Nikon Z5

| Stage | SnapBridge Bottleneck | Z-Bridge Optimization |
| :--- | :--- | :--- |
| Enumeration | Sequential `GetObjectInfo` oldest-first | Reverse-sorted handles + bulk `GetObjectPropList (0x9805)` with automatic `0x1008` fallback |
| Preview | Pulls large JPEGs or slow BLE thumbnails | Two-tier: `GetThumb (0x100A)` for grid, `NikonGetLargeThumb (0x90C4)` for full-screen inspect |
| Transfer | Small socket buffers / BLE fallback | 256 KB streaming chunk pipeline directly to disk / `MediaStore` / `PHPhotoLibrary` |
| Reliability | Android drops internet-less camera AP | `WifiNetworkSpecifier` + `bindProcessToNetwork`; `GetPartialObject (0x101B)` resume |
| Dual Slots | Confusing card mixing | Explicit Nikon Z5 Slot 1 (`0x00010001`) / Slot 2 (`0x00020001`) filtering |

---

## 3. Native Bridge Channel Contract (`dev.zbridge.app`)

- **MethodChannel**: `dev.zbridge.app/camera`
  - `getCapabilities`
  - `listUsbCameras`, `openUsbSession`, `closeUsbSession`, `usbListMedia`, `usbGetThumbnail`, `usbGetLargePreview`, `usbDownloadToFile`
  - `bindToCameraWifi`, `unbindCameraWifi`, `saveToGallery`
  - `bleStartScan`, `bleStopScan`, `bleConnect`, `bleDisconnect`, `bleWriteCharacteristic`, `bleReadCharacteristic`, `bleSetGpsSyncEnabled`, `bleTriggerWifiWakeup`
  - `getTempDirectory`, `getStringList`, `setStringList`
- **EventChannel**: `dev.zbridge.app/events`
  - `usb_attached`, `usb_detached`, `usb_transfer_progress`
  - `ble_device_found`, `ble_state`, `ble_gatt_log`, `location_update`
