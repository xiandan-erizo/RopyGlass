#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

APP_NAME="RopyGlass"
BUILD_DIR="$ROOT_DIR/.build/release"
APP_BUNDLE="$ROOT_DIR/dist/${APP_NAME}.app"

echo "==> [1/3] Compiling ${APP_NAME} (Release)..."
swift build -c release

echo "==> [2/3] Packaging ${APP_BUNDLE}..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"

cp "$BUILD_DIR/$APP_NAME" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
cp "$ROOT_DIR/Resources/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
if [ -f "$ROOT_DIR/Resources/AppIcon.icns" ]; then
    cp "$ROOT_DIR/Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
fi
chmod +x "$APP_BUNDLE/Contents/MacOS/$APP_NAME"

SIGN_IDENTITY="${CODESIGN_IDENTITY:-}"
if [ -z "$SIGN_IDENTITY" ]; then
    if security find-identity -v -p codesigning 2>/dev/null | grep -Fq '"RopyGlass Local Dev"'; then
        SIGN_IDENTITY="RopyGlass Local Dev"
    else
        SIGN_IDENTITY="-"
    fi
fi

if [ "$SIGN_IDENTITY" = "-" ]; then
    echo "==> [3/3] Ad-hoc signing ${APP_NAME}.app..."
else
    echo "==> [3/3] Signing ${APP_NAME}.app with '${SIGN_IDENTITY}'..."
fi
codesign --force --deep --sign "$SIGN_IDENTITY" "$APP_BUNDLE"

echo ""
echo "Done! App bundle created at: $APP_BUNDLE"
echo "Run with: open "$APP_BUNDLE""
