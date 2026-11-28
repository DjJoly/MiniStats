# MiniStats

> **一款极轻量化的 macOS 菜单栏系统监控工具** —— 装机体积不到 600 KB，常态内存占用仅约 7 MB，是同类工具中最省资源的选择之一。

原生 Swift + AppKit 编写，零第三方依赖，无 Dock 图标。仅在菜单栏以两行小字显示温度、CPU、内存和网络，点击即可展开详细菜单。

## 兼容性

- **通用二进制（Universal）**：同时包含 `x86_64` 与 `arm64` 两种架构，一份安装包同时支持 Intel Mac 和 Apple Silicon（M 系列）Mac，无需 Rosetta 转译
- **系统要求**：macOS 13.0 及以上，已适配最新的 **macOS 27 Golden Gate**
- **芯片支持**：Intel 全系 + Apple M1 / M2 / M3 / M4 / M5 / M6 全代
- **温度读取**：自动识别平台——Intel 走传统 SMC（`sp78`/`TC0P`），Apple Silicon 读取各代 CPU/GPU 核心传感器（`flt` 类型 `Tp*` / `Tg*` 键），M 芯片上温度同样正常显示，不会是 `--℃`

## 预览

**菜单栏**：双行小字，温度随高低变色，其余低调黑色，紧凑不占空间。

![菜单栏效果](assets/menubar.png)

**下拉菜单**：详细读数、原生风格容量条、控制中心式开关，底部显示本次网络统计与版本署名。

![下拉菜单效果](assets/menu.png)

## 为什么选择 MiniStats

- **极小体积**：安装包约 608 KB（含双架构），单个架构约 432 KB；大部分体积是用于高分屏清晰度的图标资源
- **超低内存**：干净启动后稳态占用约 7 MB，弹出菜单时临时升至约 14 MB（其中约 6 MB 为系统可回收缓存）
- **低功耗**：每 2 秒采样一次系统原生 API，无后台守护进程、无第三方依赖
- **隐私优先**：所有数据仅在本机读取和显示，不联网、不上传、不收集任何信息
- **原生体验**：Swift + AppKit 原生开发，macOS 控制中心风格开关与容量条，跟随系统深浅色

作为对比，同类工具 State 主进程占用约 34 MB、安装包约 25 MB（另带辅助工具约 52 MB）。MiniStats 内存约为它的 1/4，体积约为它的 1/40。

## 功能

- **菜单栏双行显示**：上排数值、下排中文标签；温度随高低变色，其余低调黑色
- **温度**：自动适配 Intel / Apple Silicon，显示摄氏度 `℃`
- **CPU / 内存 / 硬盘**：实时使用率，下拉菜单中带原生风格容量条
- **网络**：上下行速率带 `/s` 单位（如 `↑27K/s` `↓10K/s`），下拉菜单显示本次累计流量
- **下拉菜单**：四项指标可独立开关、可调节刷新频率、可设置开机启动
- **灵活开关**：每项显示都能单独关闭，关闭后菜单栏图标自动变窄，不占用其他软件空间；下拉菜单位置保持固定

## 安装

下载 [MiniStats.zip](MiniStats.zip) 并解压，把 `MiniStats.app` 拖到「应用程序」文件夹即可。Intel 与 M 芯片通用。

> 应用为 ad-hoc 签名（本机编译）。若 macOS 提示「无法打开，因为来自身份不明的开发者」，右键点击应用选择「打开」，或在「系统设置 → 隐私与安全性」中允许。

## 从源码构建

需要 macOS 及 Xcode 命令行工具（提供 `swiftc`、`plutil`、`iconutil`、`codesign`、`lipo`）：

```bash
git clone https://github.com/DjJoly/MiniStats.git
cd MiniStats
chmod +x build.sh
./build.sh
```

构建产物为当前目录下的 `MiniStats.app`（通用二进制）。脚本会自动生成图标、分别编译两种架构并用 `lipo` 合并、`-Osize` 优化、去符号、dead_strip 并签名。

## 项目结构

- `Sources/main.swift` — 全部功能源码（含双平台温度适配）
- `build.sh` — 构建脚本（双架构编译 + 图标 + 瘦身 + 签名）
- `make_icon.swift` — 图标生成脚本
- `Info.plist` — 应用配置（无 Dock 图标等）
- `assets/` — README 截图
- `MiniStats.zip` — 编译好的通用版安装包
