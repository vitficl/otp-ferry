#!/bin/bash
# Build OTP Ferry into a runnable .app bundle.
# Requires only the Xcode Command Line Tools (no full Xcode).
set -euo pipefail

cd "$(dirname "$0")"

APP_NAME="OTP Ferry"
BINARY="OTPFerry"
BUILD_DIR="build"
APP="$BUILD_DIR/$APP_NAME.app"
SDK="$(xcrun --show-sdk-path)"

echo "==> Cleaning"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "==> Compiling (Swift $(swift --version 2>/dev/null | head -1 | sed 's/.*version //;s/ .*//'))"
swiftc \
  -parse-as-library \
  -swift-version 5 \
  -O \
  -sdk "$SDK" \
  -target arm64-apple-macosx14.0 \
  -framework AppKit -framework SwiftUI -framework Vision \
  -framework CoreImage -framework CryptoKit -framework UniformTypeIdentifiers \
  -o "$APP/Contents/MacOS/$BINARY" \
  Sources/*.swift

echo "==> Icon"
if [ ! -f Resources/AppIcon.icns ]; then
  swiftc -swift-version 5 -sdk "$SDK" -target arm64-apple-macosx14.0 \
    -framework AppKit -o "$BUILD_DIR/makeicon" Tools/makeicon.swift
  "$BUILD_DIR/makeicon" "$BUILD_DIR/AppIcon.iconset"
  iconutil -c icns "$BUILD_DIR/AppIcon.iconset" -o Resources/AppIcon.icns
fi

echo "==> Assembling bundle"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "$APP/Contents/PkgInfo"

echo "==> Signing (ad-hoc - local use only, not distributable)"
xattr -cr "$APP"          # strip quarantine/Finder detritus, which codesign refuses
codesign --force --sign - --identifier cz.local.otpferry "$APP"
codesign --verify --strict "$APP" && echo "    signature verifies"

echo
echo "Built: $(pwd)/$APP"
echo "Run it with:  open '$APP'"
