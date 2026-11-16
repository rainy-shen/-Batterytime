#!/bin/bash
# 构建 BatteryTime.app + BatteryTime.dmg
set -euo pipefail
cd "$(dirname "$0")"

TC=/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin
SDK=/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk
APP=build/BatteryTime.app

rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

"$TC/swiftc" -O -swift-version 5 -sdk "$SDK" -target arm64-apple-macos13.0 \
    BatteryTime.swift -o "$APP/Contents/MacOS/BatteryTime" -framework AppKit

cp Info.plist "$APP/Contents/Info.plist"
codesign --force --deep -s - "$APP"

mkdir -p build/dmg
cp -R "$APP" build/dmg/
ln -sf /Applications build/dmg/Applications
hdiutil create -volname "BatteryTime" -srcfolder build/dmg \
    -ov -format UDZO build/BatteryTime.dmg >/dev/null

echo "OK: $PWD/build/BatteryTime.dmg"
