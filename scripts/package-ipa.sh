#!/bin/bash
# 署名なし IPA を作る（Mac で実行）。使い方: scripts/package-ipa.sh <probe|notify> <アプリ名>
set -euo pipefail

DIR="$1"
NAME="$2"
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build/$NAME-derived"
STAGING_DIR="$ROOT_DIR/build/$NAME"
IPA="$ROOT_DIR/build/$NAME.ipa"

cd "$ROOT_DIR/$DIR"
rm -rf "$STAGING_DIR"
rm -f "$IPA"
xcodegen generate

xcodebuild \
  -project "$NAME.xcodeproj" \
  -scheme "$NAME" \
  -configuration Release \
  -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  -derivedDataPath "$BUILD_DIR" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY='' \
  build

APP="$BUILD_DIR/Build/Products/Release-iphoneos/$NAME.app"
test -d "$APP"
mkdir -p "$STAGING_DIR/Payload"
ditto "$APP" "$STAGING_DIR/Payload/$NAME.app"
cd "$STAGING_DIR"
ditto -c -k --sequesterRsrc --keepParent Payload "$IPA"
unzip -tq "$IPA"
echo "Created $IPA"
