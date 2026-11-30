# Z-Bridge

Cross-platform high-speed alternative to Nikon SnapBridge for **Nikon Z5** (and Z-series cameras), built with **Flutter (Android + iOS + Web preview)**, a pure-Dart **PTP/IP + BLE** core, and native **USB-C / Wi-Fi / Photos / CoreBluetooth** bridges.

---

## Why Z-Bridge?

SnapBridge is slow primarily because:
1. Default BLE auto-link pushes downsized 2MP thumbnails over Bluetooth or spends long handshakes falling back to 2.4GHz Wi-Fi (`2–5 MB/s`).
2. Enumerating large SD cards object-by-object via sequential `GetObjectInfo` causes long stalls before you even see your newest shots.

**Z-Bridge solves both:**
- **USB-C Direct PTP (`Android USB Host` / `iOS ImageCaptureCore`)**: Plug a USB-C cable directly into your Nikon Z5 for full-speed wired transfer with 256 KB streaming buffers straight to phone storage / gallery.
- **Wi-Fi 5GHz PTP/IP (TCP `15740`)**: Direct dual-socket CIPA DC-X005 implementation with `WifiNetworkSpecifier` (Android) and `NEHotspotConfiguration` (iOS) network binding so the OS never drops the camera Wi-Fi when there is no internet access.
- **Newest-First Bulk Enumeration**: Fetches handles in reverse order and uses MTP `GetObjectPropList (0x9805)` (with transparent fallback to `GetObjectInfo 0x1008`) plus Nikon `GetLargeThumb (0x90C4)` for instant raw-free previewing.
- **Resumable Transfers & Ledger Deduplication**: Uses `GetPartialObject (0x101B)` for mid-stream recovery and tracks transferred items across reconnects.
- **BLE GPS & Time Sync**: Implements Nikon Smart-Device GATT (`0000de00-3dd4-4255-8d62-6dc7b9bd5561`) clock sync (`0x2006`), Nikon DD° MM.mmmm' coordinate injection (`0x2007`), and a live GATT Diagnostic Inspector for on-camera calibration.
- **Built-in Nikon Z5 Simulator**: Test every workflow (dual UHS-II SD slots, NEF/JPG/MOV browsing, batch downloads, MB/s telemetry, BLE hex payloads) without physical hardware.

---

## Repository Layout

```text
nikon-apk/
├── app/                         # Flutter mobile & web app (Android + iOS + Web)
├── packages/
│   ├── nikon_ptp/               # Pure-Dart PTP/IP engine, BLE codecs, & Z5 TCP simulator
│   └── zbridge_native/          # Android (Kotlin) & iOS (Swift) hardware plugin
├── docker/                      # Containerized Flutter + Android SDK build environment
├── docker-compose.yml           # `dev` toolchain container & standalone `z5-sim` server
├── Makefile                     # One-command test, lint, build, and simulator targets
└── .github/workflows/ci.yml     # CI pipeline for Dart, Flutter, Android, and macOS Swift
```

---

## Quick Start (Dockerized Environment)

No local Flutter, JDK, or Android SDK installation is required on your workstation.

```bash
# 1. Build the Docker dev container
make docker-build

# 2. Run all Dart PTP protocol & TCP loopback E2E tests
make test-ptp

# 3. Run Flutter analyzer & widget tests
make test-app

# 4. Run Android Kotlin USB PTP unit tests
make test-android

# 5. Build debug Android APK (arm64-v8a)
make build-apk

# 6. Build release Android APK (arm64-v8a sideload)
make build-apk-release

# 7. Run SwiftCore tests + iOS Swift syntax check (macOS host with Xcode)
make test-swift
```

> **Android Release Signing Note**: `make build-apk-release` produces a compact `arm64-v8a` release APK at `app/build/app/outputs/flutter-apk/app-release.apk`. By default `app/android/app/build.gradle.kts` signs `release` with debug keys for easy local sideloading; for store or production distribution, add `app/android/key.properties` (already `.gitignore`d) and wire your release `signingConfig` in `app/android/app/build.gradle.kts`.

To run the standalone **Nikon Z5 PTP/IP TCP Simulator** on port `15740`:

```bash
make sim-server
```

---

## Real Camera Connection Guide (Nikon Z5)

1. **USB-C Wired Mode**:
   - On Nikon Z5: connect USB-C cable directly to Android/iPhone (iPhone 15+ USB-C or Lightning Camera Adapter).
   - Open Z-Bridge → **连接 (Connect)** → **USB-C 有线直连** → grant USB permission.
2. **Wi-Fi 5GHz Mode**:
   - On Nikon Z5 menu: **网络菜单 → 连接到智能设备 → Wi-Fi 连接** (enable 5GHz band in camera Wi-Fi settings for maximum speed).
   - Join the Z5 Wi-Fi hotspot (`192.168.1.1:15740`) in Z-Bridge → **Wi-Fi 高速传输**.
   - **iOS Real-Device Note**: Programmatic Wi-Fi joining via `NEHotspotConfigurationManager` requires the **Hotspot Configuration** capability (`com.apple.developer.networking.HotspotConfiguration` in `Runner.entitlements`) signed with a paid Apple Developer provisioning profile; without it, join the camera Wi-Fi in iOS Settings and connect directly via `192.168.1.1:15740`.
3. **BLE GPS & Time Sync**:
   - On Nikon Z5: **连接到智能设备 → 配对(蓝牙)**.
   - Use **蓝牙 & GPS** tab to push phone GPS coordinates (`0x2007`) and clock (`0x2006`). Use the built-in **GATT 诊断日志** panel to record firmware-specific Wi-Fi wakeup characteristics on your body.

---

## License

MIT — see [LICENSE](LICENSE).
