#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
ICONSET_DIR="$BUILD_DIR/AppIcon.iconset"
APP_BUNDLE="$ROOT_DIR/DisableSleep.app"
MIN_MACOS="13.0"

SIGN_IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application/ {print $2; exit}')}"
if [[ -z "$SIGN_IDENTITY" ]]; then
    SIGN_IDENTITY="$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/ {print $2; exit}')"
fi
if [[ -z "$SIGN_IDENTITY" ]]; then
    echo "Error: No 'Developer ID Application' or 'Apple Development' code-signing identity found in Keychain." >&2
    exit 1
fi
echo "==> Using signing identity: $SIGN_IDENTITY"

rm -rf "$BUILD_DIR" "$APP_BUNDLE"
mkdir -p "$BUILD_DIR"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"
mkdir -p "$APP_BUNDLE/Contents/Library/LaunchDaemons"

echo "==> Generating AppIcon.icns..."
swift "$ROOT_DIR/scripts/generate_icon.swift" "$ICONSET_DIR"
iconutil -c icns "$ICONSET_DIR" -o "$APP_BUNDLE/Contents/Resources/AppIcon.icns"

if [[ -d "$ROOT_DIR/web/assets" ]]; then
    cp "$ICONSET_DIR/icon_256x256@2x.png" "$ROOT_DIR/web/assets/app-icon.png"
    cp "$ICONSET_DIR/icon_32x32@2x.png" "$ROOT_DIR/web/assets/favicon.png"
fi

HELPER_SOURCES=(
    "$ROOT_DIR/Sources/HelperProtocol.swift"
    "$ROOT_DIR/Sources/HelperMain.swift"
)

APP_SOURCES=(
    "$ROOT_DIR/Sources/HelperProtocol.swift"
    "$ROOT_DIR/Sources/Models.swift"
    "$ROOT_DIR/Sources/PowerMonitor.swift"
    "$ROOT_DIR/Sources/AgentMonitor.swift"
    "$ROOT_DIR/Sources/SleepController.swift"
    "$ROOT_DIR/Sources/PopoverView.swift"
    "$ROOT_DIR/Sources/AppDelegate.swift"
)

echo "==> Compiling DisableSleepHelper (Universal: arm64 + x86_64, macOS $MIN_MACOS+)..."
for ARCH in arm64 x86_64; do
    swiftc \
        -O \
        -swift-version 6 \
        -target "${ARCH}-apple-macos${MIN_MACOS}" \
        -framework Foundation \
        -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker "$ROOT_DIR/Resources/Helper-Info.plist" \
        "${HELPER_SOURCES[@]}" \
        -o "$BUILD_DIR/DisableSleepHelper-${ARCH}"
done
lipo -create \
    "$BUILD_DIR/DisableSleepHelper-arm64" \
    "$BUILD_DIR/DisableSleepHelper-x86_64" \
    -output "$APP_BUNDLE/Contents/MacOS/DisableSleepHelper"

echo "==> Compiling DisableSleep (Universal: arm64 + x86_64, macOS $MIN_MACOS+)..."
for ARCH in arm64 x86_64; do
    swiftc \
        -O \
        -swift-version 6 \
        -target "${ARCH}-apple-macos${MIN_MACOS}" \
        -framework AppKit \
        -framework SwiftUI \
        -framework IOKit \
        -framework ServiceManagement \
        "${APP_SOURCES[@]}" \
        -o "$BUILD_DIR/DisableSleep-${ARCH}"
done
lipo -create \
    "$BUILD_DIR/DisableSleep-arm64" \
    "$BUILD_DIR/DisableSleep-x86_64" \
    -output "$APP_BUNDLE/Contents/MacOS/DisableSleep"

cp "$ROOT_DIR/Resources/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
cp "$ROOT_DIR/Resources/com.filipbukovina.DisableSleep.helper.plist" \
   "$APP_BUNDLE/Contents/Library/LaunchDaemons/com.filipbukovina.DisableSleep.helper.plist"

echo "==> Signing helper and app bundle with Hardened Runtime..."
TS_FLAG="--timestamp"
if ! codesign --force --options runtime $TS_FLAG \
    --identifier "com.filipbukovina.DisableSleep.helper" \
    --sign "$SIGN_IDENTITY" \
    "$APP_BUNDLE/Contents/MacOS/DisableSleepHelper" 2>/dev/null; then
    TS_FLAG="--timestamp=none"
    codesign --force --options runtime $TS_FLAG \
        --identifier "com.filipbukovina.DisableSleep.helper" \
        --sign "$SIGN_IDENTITY" \
        "$APP_BUNDLE/Contents/MacOS/DisableSleepHelper"
fi

codesign --force --options runtime $TS_FLAG \
    --sign "$SIGN_IDENTITY" \
    "$APP_BUNDLE"

echo "==> Verifying signatures, architectures, and XPC code-signing requirements..."
lipo -info "$APP_BUNDLE/Contents/MacOS/DisableSleep" "$APP_BUNDLE/Contents/MacOS/DisableSleepHelper"
codesign --verify --deep --strict "$APP_BUNDLE"
codesign --verify -R '=identifier "com.filipbukovina.DisableSleep.helper" and anchor apple generic and certificate leaf[subject.OU] = "C2U9S337H8"' \
    "$APP_BUNDLE/Contents/MacOS/DisableSleepHelper"
codesign --verify -R '=identifier "com.filipbukovina.DisableSleep" and anchor apple generic and certificate leaf[subject.OU] = "C2U9S337H8"' \
    "$APP_BUNDLE"

rm -rf "$BUILD_DIR"
echo "==> Built and verified Universal $APP_BUNDLE successfully."
