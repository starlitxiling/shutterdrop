<div align="center">

<img src="docs/assets/icon.png" width="112" alt="ShutterDrop icon">

# ShutterDrop

**From shutter to phone in seconds, and straight to strangers by QR. A wireless camera companion built for mirrorless and DSLR photographers.**

<p><strong>English</strong> · <a href="README.zh-CN.md">简体中文</a></p>

[![Release](https://img.shields.io/github/v/release/starlitxiling/shutterdrop?color=F59E2D&label=Release)](https://github.com/starlitxiling/shutterdrop/releases/latest)
[![Android](https://img.shields.io/badge/Android-8.0%2B-142B20?logo=android&logoColor=white)](#download)
[![CI](https://github.com/starlitxiling/shutterdrop/actions/workflows/ci.yml/badge.svg)](https://github.com/starlitxiling/shutterdrop/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-2E5B43.svg)](LICENSE)

<a href="https://github.com/starlitxiling/shutterdrop/releases/latest">
  <img src="https://img.shields.io/badge/Download%20Latest%20APK-Android%208.0+-FF6A2C?style=for-the-badge&logo=android&logoColor=white" alt="Download Latest APK">
</a>

</div>

---

<p align="center">
  <img src="docs/assets/01_camera_wake_day.webp"   width="19%" alt="Camera: Power-Off Wakeup">
  <img src="docs/assets/02_photos_grid_day.webp"   width="19%" alt="Photos: Multi-Select Grid">
  <img src="docs/assets/03_preview_grade_night.webp" width="19%" alt="Darkroom: Film Grading">
  <img src="docs/assets/04_guest_drop_night.webp"  width="19%" alt="Guest Drop: QR Sharing">
  <img src="docs/assets/05_settings_card_day.webp" width="19%" alt="Settings: Photographer Card">
</p>
<p align="center"><sub>Wildlight Morning Mist (Day) and Volcanic Darkroom (Night) themes, with automatic system sync</sub></p>

## What It Solves

| When you're out shooting | How ShutterDrop handles it |
|---|---|
| Your camera is already powered off in your bag, and you want to send a few shots | **Power-Off Wakeup**: wakes your camera over BLE, auto-joins camera Wi-Fi to browse & import, then puts the camera back to sleep in one tap |
| RAW files are huge and you don't want to import the whole card just to cull | **Instant RAW Preview**: extracts embedded previews & EXIF directly from `.NEF` / `.ARW` / `.CR3` / `.RAF` / `.3FR` so you only import the keepers |
| Straight-out-of-camera JPEGs feel flat, and you don't want to open a laptop | **45 Film Recipes & EXIF Frames**: OKLab 33³ tetrahedral 3D LUT engine with Classic Neg, Portra 400, Tri-X, Nikon Cloud `.NP3`, Lightroom `.xmp` & `.cube` import, plus optional camera-parameter frames |
| You took a street portrait of a stranger and neither of you wants to swap contacts | **QR Guest Drop**: generates a scannable QR code on the spot; they scan and save directly, and links expire automatically |
| You want strangers to know where to find your portfolio | **Photographer Card**: set your signature & social handle once (Xiaohongshu / Instagram / Weibo / Douyin) and attach it automatically on every drop |

## QR Guest Drop: Two Modes

|  | **5G Fast Drop** | **Offline Hotspot** |
|---|---|---|
| What the recipient needs | Mobile signal — scan once and save | Scan to join your temporary hotspot, then scan to save |
| QR ready speed | Fast 2K usually 2–5 s · HD 4K usually 5–15 s | Instant (no cloud upload) |
| Quality tiers | Fast 2K / HD 4K / Original (≤ 60 MB per batch) | Full-Res JPEG / Original (no size limit) |
| Photographer Card | Shown on your QR paper card, optional corner frame stamp | Full interactive card with one-tap handle copy on the pickup page |
| Expiration | Auto-expires after 60 minutes | 15 / 30 / 60 minutes, or shuts down immediately when finished |
| Best for | City streets & anywhere with signal | Remote mountains, zero signal, large RAW batches, zero cloud transit |

> Photos go directly between your phone and the recipient's phone. 5G Fast Drop uses expiring temporary file relays (GPS metadata is automatically stripped while keeping camera & lens EXIF), or you can plug in your own Cloudflare Worker relay in Settings.

## Supported Cameras

| Brand | Representative Models | Connection | Instant RAW | Power-Off Wakeup | Verification |
|---|---|---|---|---|---|
| Nikon | Z5 / Z8 / Z9 | Wi-Fi + BLE | `.NEF` | ✅ | Real hardware (Z5) |
| Sony | α7R V / α7 IV / α7C II | Wi-Fi + FTP auto-push | `.ARW` | ✅ | Emulator |
| Canon | EOS R5 / R6 II | Wi-Fi (CCAPI) | `.CR3` | ✅ | Emulator |
| Fujifilm | X-T5 / GFX | Wi-Fi | `.RAF` | ✅ | Emulator |
| Hasselblad | X2D 100C / 907X | USB-C | `.3FR` / `.FFF` | ✅ X2D II | Emulator |

All five brands also support wired USB-C import. "Emulator" means verified end-to-end against the built-in camera protocol simulator — real-hardware reports are very welcome via [GitHub Issues](https://github.com/starlitxiling/shutterdrop/issues).

## Download

1. Open [Releases](https://github.com/starlitxiling/shutterdrop/releases/latest) and download `ShutterDrop-vX.Y.Z-arm64.apk` (~10 MB).
2. Allow "Install from unknown sources" if prompted by Android.
3. Choose your camera brand on first launch and complete a one-time Bluetooth pairing — after that, ShutterDrop reconnects automatically.

Requires Android 8.0 or later. iOS build is not yet published.

---

## Developers

<details>
<summary><b>Architecture & Layout</b></summary>

Flutter app + pure-Dart camera protocol & color science core + Kotlin / Swift native bridges.

```text
shutterdrop/
├── app/                        # Flutter app (dev.shutterdrop.app): Wildlight UI, state, Guest Drop
├── packages/
│   ├── camera_core/            # Brand-agnostic core: PTP/IP, MTP, EXIF, RAW preview, OKLab 33³ LUT engine, BLE wakeup catalog
│   ├── camera_drivers/         # Five brand drivers + FTP push server + virtual camera simulator
│   └── shutterdrop_native/     # Android / iOS native bridge: USB, Wi-Fi/Hotspot, MediaStore, BLE, JPEG & EXIF compressor
├── cloud/guest_drop_worker/    # Optional self-hosted 5G relay (Cloudflare Worker)
├── docker/ · docker-compose.yml
└── Makefile
```

</details>

<details>
<summary><b>One-Command Docker Build & Test</b> (no local Flutter / JDK / Android SDK required)</summary>

```bash
make docker-build      # Build the containerized dev environment
make verify-fast       # Core + drivers + native bridge + app tests
make verify-release    # All tests + Android Kotlin unit tests + Release APK + size/ELF audit
make build-apk-prod    # Production APK (simulator tools stripped)
make smoke-mumu        # End-to-end MuMu emulator smoke test
```

See [TESTING.md](TESTING.md) for the full test & release checklist, and [ARCHITECTURE.md](ARCHITECTURE.md) for protocol internals.

</details>

## License

[MIT](LICENSE)
