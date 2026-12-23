#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

bash "$ROOT_DIR/Scripts/build_app.sh"

APP_NAME="RopyGlass"
APP_BUNDLE="$ROOT_DIR/dist/${APP_NAME}.app"
DMG_STAGING="$ROOT_DIR/dist/dmg_root"
DMG_OUT="$ROOT_DIR/dist/${APP_NAME}-macOS.dmg"
ZIP_OUT="$ROOT_DIR/dist/${APP_NAME}-macOS.app.zip"

rm -rf "$DMG_STAGING" "$DMG_OUT" "$ZIP_OUT"
mkdir -p "$DMG_STAGING"
cp -R "$APP_BUNDLE" "$DMG_STAGING/"
ln -s /Applications "$DMG_STAGING/Applications"

echo "==> Creating ${DMG_OUT}..."
hdiutil create -volname "${APP_NAME}" -srcfolder "$DMG_STAGING" -ov -format UDZO "$DMG_OUT"
rm -rf "$DMG_STAGING"

echo "==> Creating ${ZIP_OUT}..."
ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$ZIP_OUT"

echo "Artifacts ready:"
ls -lh "$DMG_OUT" "$ZIP_OUT"
