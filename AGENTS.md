# ShutterDrop Repository Guide

本仓库包含 Flutter 客户端（`app/`）及共享 Dart/原生插件包（`packages/camera_core`、`packages/camera_drivers`、`packages/shutterdrop_native`）。全局工程规范、三角角色分工与通用 Code Review 标准统一遵循用户级 `AGENTS.md`，本文件仅索引仓库专属约束。

## 单一真源文档

- **系统架构与协议分层**：参见 [ARCHITECTURE.md](ARCHITECTURE.md)。
- **测试金字塔、Release 审计、MuMu 冒烟与 DST 规范**：以 [TESTING.md](TESTING.md) 为单一真源；涉及传输协议、多品牌连接状态机与持久化账本改动时，严格执行 `TESTING.md §5` 定义的**仓库专属 DST 红黑名单与四大核心不变量**。

## 日常验证入口

- 统一通过 `Makefile` 及 Docker 镜像 `nikon-apk-dev:latest` 执行静态分析与单测：
  - 全量 L1 快环：`make verify-fast`（含 `camera_core`、`camera_drivers`、`shutterdrop_native`、`app` 的分析与全量单测/DST）
  - 单包快速验证：`make test-core`、`make test-drivers`、`make test-native`、`make test-app`
  - 发版审计与真包冒烟：`make verify-release`、`make smoke-mumu`
