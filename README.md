# ShutterDrop (`快门直传`)

Cross-platform, multi-brand high-speed camera transfer & instant sharing app for **Hasselblad, Sony, Nikon, Canon, and Fujifilm**, built with **Flutter (Android + iOS + Web)**, pure-Dart camera protocol/EXIF/RAW cores, and native **USB-C / Wi-Fi / Photos / Share / CoreBluetooth** bridges.

---

## Key Capabilities

- **5-Brand Hardware Abstraction (`camera_core` + `camera_drivers`)**:
  - **Hasselblad** (X2D 100C / 907X): 64-bit USB-C MTP + dual storage (`Built-in 1TB SSD` & `CFexpress Type B`), instant `.3FR`/`.FFF` embedded JPEG preview extraction, Wi-Fi driver extension hook.
  - **Sony** (α7R V / α7 IV / α7C II): USB-C MTP, Camera Remote HTTP JSON-RPC, and **built-in high-speed RFC 959 FTP Push Receiver** for 5GHz wireless camera-to-phone auto-push.
  - **Nikon** (Z5 / Z8 / Z9): Wi-Fi PTP/IP (`15740`), bulk `GetObjectPropList (0x9805)` + `GetLargeThumb (0x90C4)`, `GetPartialObject (0x101B)` resume, USB-C MTP, and BLE `0xDE00` GPS (`0x2007`) & clock (`0x2006`) sync.
  - **Canon** (EOS R5 / R6 II): CCAPI HTTP REST + USB-C MTP + `.CR3` `PRVW` embedded preview extraction.
  - **Fujifilm** (X-T5 / GFX): Port `55740` PTP/IP variant + USB-C MTP + `.RAF` embedded JPEG extraction.
- **Zero-Wait Instant Sharing & Film Filter Workflow**:
  - **RAW Embedded JPEG Preview**: Pulls crisp embedded previews + EXIF metadata (`make`, `model`, `lens`, `focal length`, `f-number`, `shutter`, `ISO`) from `.3FR`, `.FFF`, `.ARW`, `.NEF`, `.CR3`, and `.RAF` without downloading 200 MB RAW originals first.
  - **5-Brand Recipes, Master Photographers & `.NP3` / `.xmp` / `.cube` Studio**: Built-in color recipes for **all 5 camera brands** (Nikon Imaging Cloud `Nature by Links`, Fujifilm `Classic Neg` / `CC` / `ACROS`, Sony `FL` / `IN` / `VV2`, Hasselblad `HNCS` / `XPan`, Canon `粉嫩人像` / `日系青蓝`) plus **9 Master Photographer presets** organized for landscape (`大师·拍景`: `王家卫` / `韦斯安德森` / `亚当斯` / `索尔莱特`) and portrait (`大师·拍人`: `滨田英明` / `川内伦子` / `林德伯格` / `陈漫` / `岩井俊二`), stored as tiny lazy-compiled parametric structs (`~3 KB`). Supports `.NP3`, `.xmp`, `.cube` imports, Cross-Brand Color Match, and stripped + R8-shrunk Release APKs.
  - **EXIF Watermark Studio**: Live 4-mode preview (`Classic White Gallery`, `Dark Film`, `Minimal Badge`, `Original`) composited with optional filters via `dart:ui` to high-resolution PNGs (keeping borders clean and untinted).
  - **No-WeChat Face-to-Face Guest Drop (`扫码送图`)**:
    - **Offline LAN / Hotspot Direct Drop**: Embedded HTTP pickup server with random token, TTL expiry, pure-Dart ISO 18004 **Pickup QR** + **Hotspot Wi-Fi Auto-Join QR**, mobile-first zero-CDN H5 pickup gallery, and optional Photographer Social Card (Xiaohongshu / Instagram / Weibo / Douyin — never WeChat).
    - **5G Ephemeral Cloud Relay**: Optional Cloudflare Worker + KV template (`cloud/guest_drop_worker/`) for cellular TTL drop without joining Wi-Fi hotspots.
  - **Star/Pick Curation & 1-Tap Native Share**: Persist picks (`精选 ★`), save to `ShutterDrop` album (`MediaStore` / `PHPhotoLibrary`), and launch native Android `FileProvider` / iOS `UIActivityViewController` share sheets.
  - **5-Brand Power-Off High-Speed Transfer (`关机高速取图`)**: Unified BLE Wake-to-Wi-Fi workflow (`PowerOffWakeupCatalog`) covering Nikon (`关机时发送`), Sony (`Cnct. during Power OFF`), Canon (`Stay conn. if off`), Fujifilm (`Connect While Power Off`), and Hasselblad X2D II (`Remote Activation`), upgrading from BLE idle directly to full-speed Wi-Fi TCP and offering 1-tap `远程休眠` teardown.
  - **Built-in Multi-Brand Offline Simulators**: Test every brand, storage slot, `.3FR`/`.ARW`/`.NEF`/`.CR3`/`.RAF` preview, FTP live push, EXIF watermark rendering, power-off wake-up, and BLE telemetry without physical hardware.

---

## Repository Layout

```text
nikon-apk/
├── app/                          # Flutter mobile & web app (`dev.shutterdrop.app`)
├── cloud/guest_drop_worker/      # Optional 5G ephemeral Cloudflare Worker + KV pickup relay
├── packages/
│   ├── camera_core/              # Brand-agnostic contracts, web-safe PTP/MTP engine, EXIF & RAW preview extractor
│   ├── camera_drivers/           # Hasselblad, Sony, Nikon, Canon, Fujifilm drivers + FTP Push server + 5 simulators
│   └── shutterdrop_native/       # Android (Kotlin) & iOS (Swift) USB-C, Wi-Fi, MediaStore/Photos, Share & BLE bridge
├── docker/                       # Containerized Flutter + Android SDK build environment
├── docker-compose.yml            # `dev` toolchain container & standalone `camera-sim` CLI server
├── Makefile                      # One-command test, lint, build, and simulator targets
└── .github/workflows/ci.yml      # CI pipeline for Dart, Flutter, Android, and macOS Swift
```

---

## Quick Start (Dockerized Environment)

No local Flutter, JDK, or Android SDK installation is required on your workstation.

```bash
# 1. Build the Docker dev container
make docker-build

# 2. Run core & 5-brand driver E2E tests (TCP/HTTP/CCAPI/FTP/BLE)
make test-core
make test-drivers

# 3. Run native bridge unit tests & Flutter app widget tests
make test-native
make test-app

# 4. Run Android Kotlin USB PTP unit tests
make test-android

# 5. Build Android arm64 APKs & Flutter Web release
make build-apk
make build-apk-release   # QA/demo release APK (ENABLE_DEMO_SIM=true)
make build-apk-prod      # Clean production APK (ENABLE_DEMO_SIM=false)
make audit-apk           # Verify <15 MiB size, Defl:N & stripped .dynsym ELF symbols
make smoke-mumu          # Run automated E2E smoke test on MuMu Android 12 emulator
make build-web

# 6. Streamlined test suites (see TESTING.md for full pipeline & RC checklist)
make verify-fast
make verify-release

# 7. Run SwiftCore tests + iOS Swift syntax check (macOS host with Xcode)
make test-swift
```

> **Android Release Signing Note**: `make build-apk-release` produces an `arm64-v8a` release APK at `app/build/app/outputs/flutter-apk/app-release.apk` signed with debug keys for local sideloading; add `app/android/key.properties` and update `app/android/app/build.gradle.kts` for store distribution.
> **iOS Wi-Fi Joining Note**: Programmatic hotspot joining via `NEHotspotConfigurationManager` requires adding the `com.apple.developer.networking.HotspotConfiguration` entitlement with a paid Apple Developer profile.

---

## License

MIT — see [LICENSE](LICENSE).
