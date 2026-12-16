#!/bin/bash
# ============================================================================
# SmartRoute Lite 构建脚本
#   产物：
#     build/SmartRouteLite.app                    菜单栏应用（含守护进程）
#     build/SmartRouteLite-macOS-AppleSilicon.dmg 安装镜像（拖入 Applications）
# ============================================================================
set -euo pipefail
cd "$(dirname "$0")"

BUILD="build"
APP="$BUILD/SmartRouteLite.app"
mkdir -p "$BUILD"

echo "==> 编译守护进程（无 GUI 依赖）"
swiftc -O -swift-version 5 \
    Sources/Shared.swift Sources/DaemonMain.swift \
    -o "$BUILD/smartroute-lite-daemon"

echo "==> 编译菜单栏应用"
swiftc -O -swift-version 5 \
    Sources/Shared.swift Sources/AppMain.swift \
    -framework AppKit \
    -o "$BUILD/SmartRouteLite"

echo "==> 组装 $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BUILD/SmartRouteLite"          "$APP/Contents/MacOS/"
cp "$BUILD/smartroute-lite-daemon"  "$APP/Contents/MacOS/smartroute-lite-daemon"
cp Resources/Info.plist             "$APP/Contents/Info.plist"
cp "Resources/使用说明.txt"          "$APP/Contents/Resources/"
chmod +x "$APP/Contents/MacOS/"*

echo "==> Ad-hoc 签名"
codesign --force --deep -s - "$APP" 2>/dev/null || true

echo "==> 组装 DMG 源目录"
DMGROOT="$BUILD/dmg-root"
rm -rf "$DMGROOT"
mkdir -p "$DMGROOT"
cp -R "$APP" "$DMGROOT/"
ln -s /Applications "$DMGROOT/Applications"
cp "Resources/使用说明.txt" "$DMGROOT/"

echo "==> 生成 DMG"
hdiutil create -volname "SmartRoute Lite" \
    -srcfolder "$DMGROOT" -format UDZO -ov \
    -o "$BUILD/SmartRouteLite-macOS-AppleSilicon.dmg"

echo
echo "构建完成："
echo "  $APP"
echo "  $BUILD/SmartRouteLite-macOS-AppleSilicon.dmg"
