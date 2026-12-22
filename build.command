#!/bin/zsh
set -eu
cd "$(dirname "$0")"
destination="${1:-$PWD/build}"
cache="$(mktemp -d "${TMPDIR:-/tmp}/duallink.XXXXXX")"
app="$destination/双路.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Resources/Info.plist "$app/Contents/Info.plist"
cp Resources/Icon/AppIcon.icns "$app/Contents/Resources/"
plutil -lint "$app/Contents/Info.plist"
swiftc -swift-version 5 -target arm64-apple-macosx14.0 -O -whole-module-optimization -module-cache-path "${MODULE_CACHE:-$cache}" -module-name DualLink Sources/*.swift -o "$app/Contents/MacOS/DualLink"
codesign --force --sign - --identifier local.duallink.mac "$app"
codesign --verify --deep --strict "$app"
echo "$app"
