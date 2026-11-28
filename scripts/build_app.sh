#!/usr/bin/env bash
# build_app.sh - Builds the standalone macOS KindleFill.app bundle + C helpers (MTP and USB Mass Storage).
# Stages and signs in /tmp to avoid iCloud Drive (fileproviderd) xattr detritus
# when the repository lives inside ~/Documents or ~/Desktop.
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Jo-ReverseLab
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/KindleFill.app"
STAGE_DIR="/tmp/kindlefill_stage_$$"
STAGE_APP="$STAGE_DIR/KindleFill.app"
CONTENTS="$STAGE_APP/Contents"
MACOS_DIR="$CONTENTS/MacOS"
HELPERS_DIR="$CONTENTS/Helpers"
RESOURCES_DIR="$CONTENTS/Resources"

cleanup() {
  rm -rf "$STAGE_DIR"
}
trap cleanup EXIT

BREW_PREFIX="$(brew --prefix)"
LIBMTP_PREFIX="$(brew --prefix libmtp 2>/dev/null || echo "$BREW_PREFIX")"
ARCH="$(uname -m)"

mkdir -p "$BUILD_DIR" "$MACOS_DIR" "$HELPERS_DIR" "$RESOURCES_DIR"
MODULE_CACHE="$BUILD_DIR/.module-cache"
mkdir -p "$MODULE_CACHE"
export CLANG_MODULE_CACHE_PATH="$MODULE_CACHE"

echo "==> Building C helpers..."
for tool in kindlefill kindleclean kindlels; do
  cc -O2 -std=c11 -Wall -Wextra -Werror \
    "$ROOT_DIR/mtp-core/$tool.c" \
    -o "$BUILD_DIR/$tool" \
    -I"$LIBMTP_PREFIX/include" \
    -I"$BREW_PREFIX/include" \
    -I"$BREW_PREFIX/include/libmtp" \
    -L"$LIBMTP_PREFIX/lib" \
    -L"$BREW_PREFIX/lib" \
    -lmtp
  cp "$BUILD_DIR/$tool" "$HELPERS_DIR/$tool"
done

echo "==> Generating macOS app icon..."
swift -module-cache-path "$MODULE_CACHE" "$ROOT_DIR/scripts/generate_icon.swift" "$RESOURCES_DIR/AppIcon.icns"

echo "==> Compiling SwiftUI macOS GUI ($ARCH, macOS 13.0+)..."
SDK_PATH="$(xcrun --show-sdk-path)"
swiftc -O \
  -parse-as-library \
  -module-cache-path "$MODULE_CACHE" \
  -target "${ARCH}-apple-macos13.0" \
  -sdk "$SDK_PATH" \
  -framework SwiftUI \
  -framework AppKit \
  -framework IOKit \
  "$ROOT_DIR"/app/Sources/*.swift \
  -o "$MACOS_DIR/KindleFill"

cp "$ROOT_DIR/app/Info.plist" "$CONTENTS/Info.plist"

if command -v codesign >/dev/null 2>&1; then
  echo "==> Ad-hoc signing KindleFill.app (inside-out)..."
  for tool in kindlefill kindleclean kindlels; do
    codesign --force --sign - "$HELPERS_DIR/$tool"
  done
  codesign --force --sign - "$STAGE_APP"
  codesign --verify --deep --strict "$STAGE_APP"
fi

rm -rf "$APP_BUNDLE"
ditto --norsrc "$STAGE_APP" "$APP_BUNDLE"

echo "==> Done: $APP_BUNDLE"
