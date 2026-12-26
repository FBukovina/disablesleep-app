#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$ROOT_DIR/DisableSleep.app"
INFO_PLIST="$ROOT_DIR/Resources/Info.plist"

VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$INFO_PLIST")"
BUILD_NUM="$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$INFO_PLIST")"

echo "==> Building DisableSleep v${VERSION} (${BUILD_NUM})..."
"$ROOT_DIR/scripts/build.sh"

SIGN_IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application/ {print $2; exit}')}"
if [[ -z "$SIGN_IDENTITY" ]]; then
    SIGN_IDENTITY="$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/ {print $2; exit}')"
fi

rm -rf "$DIST_DIR"
mkdir -p "$DIST_DIR"

DMG_NAME="DisableSleep-${VERSION}.dmg"
ZIP_NAME="DisableSleep-${VERSION}-macOS.zip"
DMG_PATH="$DIST_DIR/$DMG_NAME"
ZIP_PATH="$DIST_DIR/$ZIP_NAME"

echo "==> Creating ZIP archive ($ZIP_NAME)..."
ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$ZIP_PATH"

echo "==> Creating DMG installer ($DMG_NAME)..."
STAGE_DIR="$(mktemp -d)"
trap 'rm -rf "$STAGE_DIR"' EXIT

ditto "$APP_BUNDLE" "$STAGE_DIR/DisableSleep.app"
ln -s /Applications "$STAGE_DIR/Applications"

hdiutil create \
    -volname "DisableSleep" \
    -srcfolder "$STAGE_DIR" \
    -ov \
    -format UDZO \
    "$DMG_PATH" >/dev/null

if [[ -n "$SIGN_IDENTITY" ]]; then
    codesign --force --sign "$SIGN_IDENTITY" --timestamp=none "$DMG_PATH" || true
fi

DMG_SHA256="$(shasum -a 256 "$DMG_PATH" | awk '{print $1}')"
ZIP_SHA256="$(shasum -a 256 "$ZIP_PATH" | awk '{print $1}')"
DMG_BYTES="$(stat -f%z "$DMG_PATH")"
ZIP_BYTES="$(stat -f%z "$ZIP_PATH")"

(cd "$DIST_DIR" && shasum -a 256 "$DMG_NAME" "$ZIP_NAME" > SHA256SUMS.txt)

PUB_REPO="${PUBLIC_RELEASE_REPO:-FBukovina/disablesleep-app}"
TAG="v${VERSION}"

cat > "$DIST_DIR/latest.json" <<EOF
{
  "name": "DisableSleep",
  "version": "${VERSION}",
  "build": "${BUILD_NUM}",
  "tag": "${TAG}",
  "minimumSystemVersion": "13.0",
  "architectures": ["arm64", "x86_64"],
  "dmg": {
    "filename": "${DMG_NAME}",
    "url": "https://github.com/${PUB_REPO}/releases/download/${TAG}/${DMG_NAME}",
    "latestUrl": "https://github.com/${PUB_REPO}/releases/latest/download/${DMG_NAME}",
    "sha256": "${DMG_SHA256}",
    "sizeBytes": ${DMG_BYTES}
  },
  "zip": {
    "filename": "${ZIP_NAME}",
    "url": "https://github.com/${PUB_REPO}/releases/download/${TAG}/${ZIP_NAME}",
    "latestUrl": "https://github.com/${PUB_REPO}/releases/latest/download/${ZIP_NAME}",
    "sha256": "${ZIP_SHA256}",
    "sizeBytes": ${ZIP_BYTES}
  }
}
EOF

echo "==> Packaged release artifacts in $DIST_DIR:"
ls -lh "$DIST_DIR"
cat "$DIST_DIR/SHA256SUMS.txt"
