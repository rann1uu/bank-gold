#!/bin/bash

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DIST_DIR="${1:-$ROOT_DIR/dist}"
BUILD_DIR="$(mktemp -d "${TMPDIR:-/tmp}/zheshang-gold-build.XXXXXX")"
APP_NAME="银行金价"
APP_DIR="$DIST_DIR/$APP_NAME.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

if [[ -e "$DIST_DIR" ]]; then
  echo "输出目录已存在：$DIST_DIR"
  echo "请先移走该目录，或把新的输出目录作为第一个参数传入。"
  exit 1
fi

mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

swiftc \
  -parse-as-library \
  -O \
  -target arm64-apple-macos13.0 \
  -framework AppKit \
  -framework ServiceManagement \
  -framework UserNotifications \
  "$ROOT_DIR/GoldMonitor.swift" \
  -o "$BUILD_DIR/ZheshangGold-arm64"

swiftc \
  -parse-as-library \
  -O \
  -target x86_64-apple-macos13.0 \
  -framework AppKit \
  -framework ServiceManagement \
  -framework UserNotifications \
  "$ROOT_DIR/GoldMonitor.swift" \
  -o "$BUILD_DIR/ZheshangGold-x86_64"

lipo -create \
  "$BUILD_DIR/ZheshangGold-arm64" \
  "$BUILD_DIR/ZheshangGold-x86_64" \
  -output "$MACOS_DIR/ZheshangGold"

swiftc \
  -O \
  -framework AppKit \
  "$ROOT_DIR/IconMaker.swift" \
  -o "$BUILD_DIR/IconMaker"

"$BUILD_DIR/IconMaker" "$BUILD_DIR/AppIcon-1024.png"
ICONSET_DIR="$BUILD_DIR/AppIcon.iconset"
mkdir -p "$ICONSET_DIR"

make_icon() {
  local pixels="$1"
  local filename="$2"
  sips -z "$pixels" "$pixels" "$BUILD_DIR/AppIcon-1024.png" --out "$ICONSET_DIR/$filename" >/dev/null
}

make_icon 16 icon_16x16.png
make_icon 32 icon_16x16@2x.png
make_icon 32 icon_32x32.png
make_icon 64 icon_32x32@2x.png
make_icon 128 icon_128x128.png
make_icon 256 icon_128x128@2x.png
make_icon 256 icon_256x256.png
make_icon 512 icon_256x256@2x.png
make_icon 512 icon_512x512.png
make_icon 1024 icon_512x512@2x.png

iconutil -c icns "$ICONSET_DIR" -o "$RESOURCES_DIR/AppIcon.icns"
cp "$ROOT_DIR/Info.plist" "$CONTENTS_DIR/Info.plist"
chmod +x "$MACOS_DIR/ZheshangGold"

codesign --force --deep --sign - "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR"
"$MACOS_DIR/ZheshangGold" --self-test

PACKAGE_DIR="$BUILD_DIR/package"
mkdir -p "$PACKAGE_DIR"
cp -R "$APP_DIR" "$PACKAGE_DIR/"
cp "$ROOT_DIR/使用说明.md" "$PACKAGE_DIR/"

(
  cd "$PACKAGE_DIR"
  COPYFILE_DISABLE=1 /usr/bin/zip -qry "$DIST_DIR/BankGold-macOS.zip" .
)

echo "构建完成："
echo "$APP_DIR"
echo "$DIST_DIR/BankGold-macOS.zip"
