#!/bin/zsh
set -e
ROOT="${0:A:h}"
APP="$ROOT/MiniStats.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

# 二进制 plist（751B → 332B）
plutil -convert binary1 "$ROOT/Info.plist" -o "$APP/Contents/Info.plist"

# 图标：生成精简槽位集后打包（macOS 自动缩放缺失的 @2x）
ICONSET="/tmp/MiniStats_build.iconset"
rm -rf "$ICONSET"
mkdir -p "$ICONSET"
swiftc "$ROOT/make_icon.swift" -o /tmp/MiniStats_makeicon
/tmp/MiniStats_makeicon
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/MiniStats.icns"
rm -rf "$ICONSET"

# 双架构编译（Intel x86_64 + Apple Silicon arm64），部署目标 macOS 13+
# -Osize 优化体积 + dead_strip 去死代码
swiftc -Osize -swift-version 5 -target x86_64-apple-macos13.0 -Xlinker -dead_strip \
    "$ROOT/Sources/main.swift" -o /tmp/MiniStats_x86
swiftc -Osize -swift-version 5 -target arm64-apple-macos13.0 -Xlinker -dead_strip \
    "$ROOT/Sources/main.swift" -o /tmp/MiniStats_arm
lipo -create /tmp/MiniStats_x86 /tmp/MiniStats_arm -output "$APP/Contents/MacOS/MiniStats"
strip -x "$APP/Contents/MacOS/MiniStats"

# ad-hoc 签名，避免 Gatekeeper 拦截
codesign --force --deep --sign - "$APP" 2>/dev/null || true
echo "已构建: $APP"
echo "架构: $(lipo -info "$APP/Contents/MacOS/MiniStats" 2>&1)"
echo "体积: $(du -sh "$APP" | cut -f1)"
