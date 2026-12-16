# ShutterDrop 测试链路与发布验收规范

本文档沉淀了 **ShutterDrop (`dev.shutterdrop.app`)** 面向日常开发、合入回归与正式发版（RC）的精简测试链路。核心原则：**高频反馈靠毫秒级单测，发布信心靠 Release APK 包体审计 + MuMu 真包冒烟 + 发版前真机硬件清单**。

---

## 1. 四层测试金字塔

| 层级 | 覆盖范围 | 执行方式 | 目标 |
| :--- | :--- | :--- | :--- |
| **L1 · 静态分析与单元测试** | 协议解析（PTP/IP、MTP、BLE）、`.NP3`/`.xmp`/`.cube` 滤镜编译与懒缓存、5 品牌驱动状态机、Widget 交互、Android Kotlin / iOS Swift 原生测试及核心传输/账本确定性模拟测试（DST） | `make verify-fast`（按需加 `make test-android` / `make test-swift`） | 20–40 秒内拦截逻辑回归；5 品牌差异与 29 款滤镜全在 L1 穷举 |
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

---

## 5. 仓库专属确定性模拟测试（DST）规范

本节定义 ShutterDrop 仓库内实用主义 DST 的适用边界、解耦约定、核心不变量与执行门禁，防止在低收益 UI/像素管线上过度工程，同时守住协议重组、弱网续传与持久化账本恢复的高风险底线。

### 5.1 必上 DST 白名单

修改以下传输协议与容错状态核心时，必须同步维护或新增 `Seed` 驱动 DST 用例与全局不变量断言：

1. **`packages/camera_core`**：`PtpIpFrameDecoder`（任意 TCP 粘包/半包/跨包头切分、大载荷流式分帧与畸形帧防御）与 `PtpEngine`（`downloadObject` / `downloadObjectResumable` 分段偏移续传、`DeviceBusy` 退避、`CancelToken` 尾块取消边界）。
2. **`packages/camera_drivers`**：五品牌无线连接与拉流状态机（`BLE 关机唤醒 → Wi-Fi 绑定 → 高速拉流 → 自动休眠`、`0x9805` 批量属性回退与 `>150` 大卡双槽分页，基于真实 `VirtualCameraCatalog` + `InMemoryPtpTransport` 外包确定性故障注入传输层）。
3. **`app/lib/src/state`**：`TransferLedger` 持久化去重账本（按桶懒加载合并防覆盖、persist-before-commit、串行原子 `togglePicked`、跨崩溃冷重启恢复）与 `Guest Drop` 访客隔离生命周期。

### 5.2 禁上 DST 黑名单（防过度工程）

- `app/lib/src/ui/` 所有 Flutter 页面、组件、弹窗与主题排版（走 Widget 单测与真机/模拟器 UI 验收）。
- `.NP3` / `.xmp` / `.cube` 3D LUT 像素调色管线（走黄金色彩审计单测与模拟器截图验收）。

### 5.3 时钟/故障总线解耦与四大核心不变量

- **零新增第三方依赖**：统一使用 `dart:math` `Random(seed)` + 纯 Dart `ZoneSpecification` 虚拟时钟接管 `Timer` / `Future.delayed`。
- **禁止轮询睡眠与超时假绿**：严禁在 DST 中使用固定毫秒睡眠轮询或超时静默放行，须按状态监听事件推进，并在超时时附带 `seed`、`step` 与最近操作轨迹显式报错。
- **四大核心不变量**：
  1. **分帧等价性**：同一合法 PTP/IP 报文序列在任意字节切分下，产出的报文序列与负载 SHA-256 必须 100% 一致；畸形/截断帧须干净报错且不死循环。
  2. **续传零静默损坏与故障隔离**：断连/取消绝不伪造完成或污染账本，完成对象重组字节与源对象 100% 逐字节一致；测试断言必须严格区分主动取消与提前掉线。
  3. **账本防覆盖与原片/2K 模式隔离**：首次读盘局部/瞬时失败后直接写入绝不整表覆盖磁盘历史记录；`fast2k`（`markPreview2kTransferred`）与 `original`（`contains`）严格隔离，跨崩溃冷重启后与最后一次成功落盘快照完全一致。
  4. **输出轨迹可重放**：同一 `Seed` 重跑事件与输出轨迹完全确定，重放摘要须纳入实际故障结果与提交后规范化状态快照（不得仅对输入指令做摘要）。

### 5.4 执行门禁

- 纳入 L1 快环 `make verify-fast`（Docker `nikon-apk-dev:latest` 内 `test-core` / `test-drivers` / `test-app`），整套 DST 总耗时控制在 `<15s`。
