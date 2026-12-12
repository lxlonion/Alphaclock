#!/bin/bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="${ALPHACLOCK_BUILD_DIR:-${FLOATING_CLOCK_BUILD_DIR:-$PROJECT_DIR/.build}}"
OUTPUT_DIR="${ALPHACLOCK_OUTPUT_DIR:-${FLOATING_CLOCK_OUTPUT_DIR:-$PROJECT_DIR/dist}}"
export CLANG_MODULE_CACHE_PATH="$BUILD_DIR/ModuleCache"
export SWIFTPM_MODULECACHE_OVERRIDE="$CLANG_MODULE_CACHE_PATH"

SDK_PATH="$(xcrun --sdk macosx --show-sdk-path)"
SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
MINIMUM_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$PROJECT_DIR/Resources/Info.plist")"
SWIFT_OPTIONS=(--disable-sandbox --sdk "$SDK_PATH" --package-path "$PROJECT_DIR" --scratch-path "$BUILD_DIR" --cache-path "$BUILD_DIR/cache" --config-path "$BUILD_DIR/config" --security-path "$BUILD_DIR/security")
SWIFT_OPTIONS+=(-Xlinker -platform_version -Xlinker macos -Xlinker "$MINIMUM_VERSION" -Xlinker "$SDK_VERSION")
swift build "${SWIFT_OPTIONS[@]}" --configuration release --product Alphaclock -debug-info-format none
BIN_DIR="$(swift build "${SWIFT_OPTIONS[@]}" --configuration release --show-bin-path)"
APP_DIR="$OUTPUT_DIR/Alphaclock.app"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "$BIN_DIR/Alphaclock" "$APP_DIR/Contents/MacOS/Alphaclock"
cp "$PROJECT_DIR/Resources/Info.plist" "$APP_DIR/Contents/Info.plist"
if [ -f "$PROJECT_DIR/Resources/AppIcon.icns" ]; then
    cp "$PROJECT_DIR/Resources/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"
fi
codesign --force --deep --sign - "$APP_DIR"
printf 'Built: %s\n' "$APP_DIR"
