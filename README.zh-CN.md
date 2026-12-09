<div align="center">

<img src="docs/assets/icon.png" width="112" alt="ShutterDrop icon">

# ShutterDrop · 快门直传

**拍完即到手机，扫码就能送图。给用无反和单反的摄影师的相机伴侣。**

<p><a href="README.md">English</a> · <strong>简体中文</strong></p>

[![Release](https://img.shields.io/github/v/release/starlitxiling/shutterdrop?color=F59E2D&label=Release)](https://github.com/starlitxiling/shutterdrop/releases/latest)
[![Android](https://img.shields.io/badge/Android-8.0%2B-142B20?logo=android&logoColor=white)](#下载)
[![CI](https://github.com/starlitxiling/shutterdrop/actions/workflows/ci.yml/badge.svg)](https://github.com/starlitxiling/shutterdrop/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-2E5B43.svg)](LICENSE)

<a href="https://github.com/starlitxiling/shutterdrop/releases/latest">
  <img src="https://img.shields.io/badge/下载最新%20APK-Android%208.0+-FF6A2C?style=for-the-badge&logo=android&logoColor=white" alt="下载最新 APK">
</a>

</div>

---

<p align="center">
  <img src="docs/assets/01_camera_wake_day.webp"   width="19%" alt="相机：关机唤醒">
  <img src="docs/assets/02_photos_grid_day.webp"   width="19%" alt="照片：网格选片">
  <img src="docs/assets/03_preview_grade_night.webp" width="19%" alt="暗房：原片与成片">
  <img src="docs/assets/04_guest_drop_night.webp"  width="19%" alt="送给路人：扫码取图">
  <img src="docs/assets/05_settings_card_day.webp" width="19%" alt="设置：摄影师名片">
</p>
<p align="center"><sub>晨雾（日间）与火山暗房（夜间）两种界面氛围，可跟随系统切换</sub></p>

## 它解决什么

| 你遇到的情况 | ShutterDrop 怎么做 |
|---|---|
| 相机已经关机放进包里，想先把几张发给朋友 | **关机唤醒**：蓝牙把相机叫醒，自动切到相机 Wi-Fi 读取照片，导完一键让相机休眠 |
| RAW 太大，手机上看不了也不想全导 | **RAW 秒看**：直接读取 RAW 内嵌的预览图和 EXIF，挑中了再导入原片 |
| 直出不够有味道，又不想打开电脑 | **45 款胶片配方 + 画框水印**：OKLab 33³ 四面体 3D LUT 引擎，内置 Classic Neg、Portra 400、Tri-X 等配方并支持导入 `.NP3` / `.xmp` / `.cube`，可加带机身参数的画框 |
| 街头给陌生人拍了照，不想互加微信 | **扫码送图**：生成二维码，对方用手机一扫就能保存，链接到期自动失效 |
| 想让路人知道去哪里找你 | **摄影师名片**：在设置里提前填好署名和主页（小红书 / Instagram / 微博 / 抖音），之后送图自动附带 |

## 扫码送图：两种方式

|  | **5G 快传** | **离线热点** |
|---|---|---|
| 对方需要 | 手机能上网，扫码即可 | 先扫码连你的临时热点，再扫码取图 |
| 出码速度 | 极速 2K 档通常 2–5 秒；高清 4K 档通常 5–15 秒 | 无需上传，就绪即出码 |
| 画质 | 极速 2K / 高清 4K / 原片（单次 ≤ 60 MB） | 高清原图 / 原片（不限大小） |
| 摄影师名片 | 显示在你的屏幕上，可选择落款到画框 | 对方的取图页上显示完整名片 |
| 有效期 | 60 分钟后自动失效 | 15 / 30 / 60 分钟，结束送图即关闭 |
| 适合 | 城市街头、有信号的地方 | 山里没信号、大文件、不想走公网 |

> 照片只在你的手机和对方手机之间传递。5G 快传使用大陆可直连的公共临时文件线路（到期删除，自动剥离 GPS 定位信息并保留机身镜头 EXIF），也可以在设置里换成你自己的 Cloudflare Worker 中转。

## 支持的相机

| 品牌 | 代表机型 | 连接方式 | RAW 秒看 | 关机唤醒 | 验证 |
|---|---|---|---|---|---|
| Nikon | Z5 / Z8 / Z9 | Wi-Fi + 蓝牙 | `.NEF` | ✅ | 真机（Z5） |
| Sony | α7R V / α7 IV / α7C II | Wi-Fi，支持 FTP 自动推图 | `.ARW` | ✅ | 模拟器 |
| Canon | EOS R5 / R6 II | Wi-Fi（CCAPI） | `.CR3` | ✅ | 模拟器 |
| Fujifilm | X-T5 / GFX | Wi-Fi | `.RAF` | ✅ | 模拟器 |
| Hasselblad | X2D 100C / 907X | USB-C | `.3FR` / `.FFF` | ✅ X2D II | 模拟器 |

所有品牌都支持 USB-C 有线导入。「模拟器」表示已通过内置相机模拟器的端到端测试，欢迎用真机反馈：[提交 Issue](https://github.com/starlitxiling/shutterdrop/issues)。

## 下载

1. 打开 [Releases](https://github.com/starlitxiling/shutterdrop/releases/latest)，下载 `ShutterDrop-vX.Y.Z-arm64.apk`（约 10 MB）。
2. 安装时允许「安装未知来源应用」。
3. 首次打开选择相机品牌，按提示完成一次蓝牙配对，之后开机即可自动连上。

需要 Android 8.0 及以上。iOS 版本暂未发布。

---

## 开发者

<details>
<summary><b>架构与目录</b></summary>

Flutter 应用 + 纯 Dart 相机协议与色彩核心 + Kotlin / Swift 原生桥。

```text
shutterdrop/
├── app/                        # Flutter 应用（dev.shutterdrop.app）：界面、状态、送图
├── packages/
│   ├── camera_core/            # 品牌无关的核心层：PTP/IP、MTP、EXIF、RAW 预览、OKLab 33³ LUT 引擎、蓝牙唤醒目录
│   ├── camera_drivers/         # 五个品牌的驱动 + FTP 推图服务 + 相机模拟器
│   └── shutterdrop_native/     # Android / iOS 原生桥：USB、Wi-Fi/热点、相册、分享、蓝牙、图片压缩
├── cloud/guest_drop_worker/    # 可选：自建 5G 送图中转（Cloudflare Worker）
├── docker/ · docker-compose.yml
└── Makefile
```

</details>

<details>
<summary><b>用 Docker 一键构建与测试</b>（本机无需安装 Flutter / JDK / Android SDK）</summary>

```bash
make docker-build      # 构建开发容器
make verify-fast       # 核心 + 驱动 + 原生桥 + 应用测试
make verify-release    # 上面全部 + Android 单测 + Release APK + 体积审计
make build-apk-prod    # 生产 APK（不含演示模拟器）
make smoke-mumu        # MuMu 模拟器端到端冒烟测试
```

完整测试流程与发版清单见 [TESTING.md](TESTING.md)，模块设计见 [ARCHITECTURE.md](ARCHITECTURE.md)。

</details>

## License

[MIT](LICENSE)
