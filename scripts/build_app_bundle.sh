#!/bin/sh
set -eu

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_CONFIG="${1:-debug}"
PRODUCT_NAME="local-screen-agent"
APP_NAME="Local Screen Agent"
APP_DIR="$ROOT_DIR/.build/$BUILD_CONFIG/$APP_NAME.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
INFO_PLIST="$ROOT_DIR/Sources/LocalScreenAgentApp/Info.plist"

cd "$ROOT_DIR"
swift build --configuration "$BUILD_CONFIG" --product "$PRODUCT_NAME"

rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR"

cp "$ROOT_DIR/.build/$BUILD_CONFIG/$PRODUCT_NAME" "$MACOS_DIR/$PRODUCT_NAME"
chmod +x "$MACOS_DIR/$PRODUCT_NAME"

cp "$INFO_PLIST" "$CONTENTS_DIR/Info.plist"

SIGN_IDENTITY="${LOCAL_SCREEN_AGENT_CODESIGN_IDENTITY:-}"
if [ -z "$SIGN_IDENTITY" ]; then
    SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
        | sed -n 's/.*"\(Apple Development: [^"]*\)".*/\1/p' \
        | head -n 1 || true)"
fi
if [ -z "$SIGN_IDENTITY" ]; then
    SIGN_IDENTITY="-"
fi

codesign --force --deep --sign "$SIGN_IDENTITY" "$APP_DIR" >/dev/null
echo "Signed with: $SIGN_IDENTITY"

echo "$APP_DIR"
