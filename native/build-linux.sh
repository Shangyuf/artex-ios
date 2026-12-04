#!/usr/bin/env bash
# 用 theos SDK + clang 在 Linux 上直接编 iOS app（ObjC + WebKit）
set -euo pipefail

SDK_ROOT="${SDK_ROOT:-$(pwd)/sdk}"
SDK=$(ls -d "$SDK_ROOT"/sdks-master/iPhoneOS*.sdk 2>/dev/null | sort -V | tail -1)
if [ -z "$SDK" ]; then echo "找不到 SDK"; ls -R "$SDK_ROOT" | head; exit 1; fi
echo "SDK: $SDK"

OUT="${1:-out}"
rm -rf "$OUT" build
mkdir -p build "$OUT"

CC=$(command -v clang)
TARGET="arm64-apple-ios15.0"
CFLAGS="-target $TARGET -isysroot $SDK -fobjc-arc -O2 -Wall -Wno-unused-variable -I$SDK/usr/include"

echo "== 编译 =="
$CC $CFLAGS -c native/main.m -o build/main.o

echo "== 链接 =="
$CC -target $TARGET -isysroot "$SDK" -fuse-ld=lld \
  -o build/Posgex build/main.o \
  -framework UIKit -framework Foundation -framework WebKit \
  -framework AVFoundation -framework UserNotifications -framework CoreGraphics -framework Photos \
  -L"$SDK/usr/lib" -lSystem

echo "== 打包 app =="
APP="$OUT/Payload/POSGEX.app"
mkdir -p "$APP"
cp build/Posgex "$APP/POSGEX"
cp native/Info.plist "$APP/Info.plist"
cp native/index.html "$APP/index.html"
for f in native/Icon-*.png; do [ -e "$f" ] && cp "$f" "$APP/"; done
chmod +x "$APP/POSGEX"

/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$APP/Info.plist" >/dev/null 2>&1 || true

echo "== 生成 ipa =="
( cd "$OUT" && zip -qry ../out.ipa Payload )
ls -la out.ipa
echo "OK"
