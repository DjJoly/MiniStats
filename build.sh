#!/bin/zsh
set -e
ROOT="${0:A:h}"
APP="$ROOT/MiniStats.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

# 二进制 plist（751B → 332B）
plutil -convert binary1 "$ROOT/Info.plist" -o "$APP/Contents/Info.plist"

# 图标：生成精简槽位集后打包（88K，macOS 自动缩放缺失的 @2x）
ICONSET="/tmp/MiniStats_build.iconset"
rm -rf "$ICONSET"
mkdir -p "$ICONSET"
swiftc "$ROOT/make_icon.swift" -o /tmp/MiniStats_makeicon
/tmp/MiniStats_makeicon
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/MiniStats.icns"
rm -rf "$ICONSET"

# -Osize 优化体积 + dead_strip 去死代码 + strip 去符号
swiftc -Osize -swift-version 5 -Xlinker -dead_strip "$ROOT/Sources/main.swift" -o "$APP/Contents/MacOS/MiniStats"
strip -x "$APP/Contents/MacOS/MiniStats"

# ad-hoc 签名，避免 Gatekeeper 拦截
codesign --force --deep --sign - "$APP" 2>/dev/null || true
echo "已构建: $APP"
echo "体积: $(du -sh "$APP" | cut -f1)"
