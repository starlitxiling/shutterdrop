# ShutterDrop 测试链路与发布验收规范

本文档沉淀了 **ShutterDrop (`dev.shutterdrop.app`)** 面向日常开发、合入回归与正式发版（RC）的精简测试链路。核心原则：**高频反馈靠毫秒级单测，发布信心靠 Release APK 包体审计 + MuMu 真包冒烟 + 发版前真机硬件清单**。

---

## 1. 四层测试金字塔

| 层级 | 覆盖范围 | 执行方式 | 目标 |
| :--- | :--- | :--- | :--- |
| **L1 · 静态分析与单元测试** | 协议解析（PTP/IP、MTP、BLE）、`.NP3`/`.xmp`/`.cube` 滤镜编译与懒缓存、5 品牌驱动状态机、Widget 交互、Android Kotlin / iOS Swift 原生测试 | `make verify-fast`（按需加 `make test-android` / `make test-swift`） | 20–40 秒内拦截逻辑回归；5 品牌差异与 29 款滤镜全在 L1 穷举 |
| **L2 · Release 产物与符号表审计** | Release APK 体积上限（默认 `< 15 MiB`）、`Defl:N` 压缩率、`libflutter.so` 零 `.debug_*` 段、`.dynsym` 动态符号完整性（`JNI_OnLoad`、`_kDartVmSnapshotData`） | `make build-apk-release && make audit-apk` | 防止因未 strip、资源未裁剪或 ProGuard 误删导致包体膨胀或运行时崩溃 |
| **L3 · MuMu 安卓 12 Release 冒烟** | 直接安装 **Release ARM64 APK** 到 MuMu 模拟器（`127.0.0.1:16385`），通过 `uiautomator dump` 走完单条黄金链路 | `make smoke-mumu` | 真包检验 R8 混淆、原生 Kotlin 插件、MediaStore 写相册、端口 `8788` 内嵌 HTTP 服务、Skia 渲染与零 `FATAL`/Flutter 异常 |
| **L4 · 实体手机 + 真机验收（RC）** | 真实安卓手机（Android 12–15）+ 真实相机（Nikon / Hasselblad / Sony / Canon / Fujifilm） | 发版前人工 Checklist（见第 4 节） | 覆盖硬件权限、双网路由、真实 BLE 握手与高像素大图 OOM 压测 |

---

## 2. 三档精简执行节奏

1. **A 档 · 日常改代码（15–30 秒）**
   - 仅跑改动所属子包：`make test-core`、`make test-drivers`、`make test-native` 或 `make test-app`。
2. **B 档 · 功能合入 / 每日回归（2–3 分钟）**
   - 不构建耗时的 212 MiB Debug APK 与 Web，仅执行：
     ```bash
     make verify-release
     make smoke-mumu
     ```
3. **C 档 · 正式发版 RC 门禁**
   - 打**纯净正式包**（关闭测试/虚拟相机演示入口）：
     ```bash
     make build-apk-prod
     make audit-apk
     ```
   - 同时保留 QA 演示包执行 `make smoke-mumu`，并在实体机完成第 4 节清单后才对外分发。
   - **务必归档每次发版生成的符号表** `app/build/app/outputs/symbols/`，用于还原线上 `--obfuscate` 堆栈。

---

## 3. 正式包 vs 测试包编译开关 & 渲染配置

- **编译隔离开关 (`ENABLE_DEMO_SIM`)**：
  - 定义在 [app_build_config.dart](app/lib/src/config/app_build_config.dart)，默认 `true`（开发/模拟器验收开启）。
  - 正式发版使用 `make build-apk-prod`（传入 `--dart-define=ENABLE_DEMO_SIM=false`），自动隐藏连接页「五品牌离线虚拟相机实验室」「模拟索尼推图」「模拟关机唤醒」、送图页「模拟路人扫码取图」以及伴侣页「模拟 BLE 配对」。
- **Android 渲染后端 (`EnableImpeller=false`)**：
  - [AndroidManifest.xml](app/android/app/src/main/AndroidManifest.xml) 已显式关闭 Impeller Vulkan（使用 Skia GLES），用于规避部分模拟器/老旧 GPU 驱动（如 MuMu `goldfish_vulkan`）下的多边形遮挡渲染伪影。

---

## 4. 发版前真机硬件 Checklist（L4）

- [ ] **高像素内存压测（OOM）**：用 24MP / 45MP / 100MP 真实 JPEG 与 RAW 内嵌预览连续套用 3D LUT + 水印合成 20 张以上，确认无闪退与明显内存泄漏。
- [ ] **Android 12–15 权限拒绝路径**：拒绝 `BLUETOOTH_SCAN` / `BLUETOOTH_CONNECT` / `ACCESS_FINE_LOCATION` / `POST_NOTIFICATIONS` 时有清晰引导且不崩溃。
- [ ] **Android 14/15 前台服务校验**：真实开启 FTP 接收或后台连续写入 GPS 时，不触发 `SecurityException` 或后台被杀。
- [ ] **双网并发绑定**：手机同时连接「无外网相机 Wi-Fi 热点」+「5G 蜂窝数据」时，PTP/IP / CCAPI / HTTP 拉图流量稳定走相机 Wi-Fi。
- [ ] **OTG 与 BLE 真机握手**：实测 USB-C OTG 权限弹窗、媒体库增量刷新及对应品牌真机的关机 BLE 唤醒与「远程休眠」行为。
