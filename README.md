# MiniStats

一款极轻量 macOS 菜单栏系统监控工具。无 Dock 图标，仅在菜单栏以两行小字显示温度、CPU、内存和网络，点击可展开详细菜单。

原生 Swift + AppKit 编写，无第三方依赖。安装包约 432 KB，常态内存占用约 7 MB。

## 功能

- **菜单栏双行显示**：上排数值、下排中文标签；温度随高低变色，其余低调黑色
- **温度**：读取 CPU 温度（SMC `sp78`），支持摄氏度 `℃`
- **CPU / 内存**：实时使用率
- **网络**：上下行速率，带 `/s` 单位（如 `↑33K/s` `↓5K/s`）
- **下拉菜单**：四个指标可独立开关、可调节刷新频率、可设置开机启动，并显示本次统计和硬盘详情
- 每项显示都可单独开关，关闭后菜单栏图标自动变窄，不占用其他软件空间

## 安装

下载 [MiniStats.zip](MiniStats.zip) 并解压，把 `MiniStats.app` 拖到「应用程序」文件夹即可。

> 应用为 ad-hoc 签名（本机编译）。若 macOS 提示「无法打开，因为来自身份不明的开发者」，右键点击应用选择「打开」，或在「系统设置 → 隐私与安全性」中允许。

## 从源码构建

需要 macOS 及 Xcode 命令行工具（提供 `swiftc`、`plutil`、`iconutil`、`codesign`）：

```bash
git clone https://github.com/DjJoly/MiniStats.git
cd MiniStats
chmod +x build.sh
./build.sh
```

构建产物为当前目录下的 `MiniStats.app`。构建脚本会自动生成图标、编译、瘦身并签名。

## 项目结构

- `Sources/main.swift` — 全部功能源码
- `build.sh` — 构建脚本（编译 + 图标 + 瘦身 + 签名）
- `make_icon.swift` — 图标生成脚本
- `Info.plist` — 应用配置（无 Dock 图标等）
- `MiniStats.zip` — 编译好的安装包

## 隐私

所有数据仅在本机读取和显示，不联网、不上传、不收集任何信息。
