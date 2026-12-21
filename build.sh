#!/bin/sh
# Build CharaOverlay.tipa with Xcode (macOS only).
# Adapted from TrollSpeed's build.sh (Lessica, MIT License).
set -eu

cd "$(dirname "$0")"

VERSION="${VERSION:-1.0}"
echo "Using version: $VERSION"

rm -rf CharaOverlay.xcarchive packages
mkdir -p packages

xcodebuild clean build archive \
  -scheme CharaOverlay \
  -project CharaOverlay.xcodeproj \
  -configuration Release \
  -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  -archivePath CharaOverlay \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  DEVELOPMENT_TEAM="" \
  IPHONEOS_DEPLOYMENT_TARGET=16.0

APP="CharaOverlay.xcarchive/Products/Applications/CharaOverlay.app"
if [ ! -d "$APP" ]; then
  echo "error: $APP not found" >&2
  find CharaOverlay.xcarchive -maxdepth 4 -print >&2 || true
  exit 1
fi

# Fake-sign nested Mach-O first (frameworks/dylibs), then the app bundle
# itself with our entitlements. TrollStore keeps these entitlements.
if [ -d "$APP/Frameworks" ]; then
  find "$APP/Frameworks" -type f | while read -r f; do
    if file "$f" | grep -q "Mach-O"; then
      ldid -S "$f" || true
    fi
  done
fi
ldid -Ssupports/entitlements.plist "$APP/CharaOverlay"

rm -rf Payload
mkdir Payload
cp -R "$APP" Payload/
zip -qr "packages/CharaOverlay_${VERSION}.tipa" Payload
rm -rf Payload

echo "Built packages/CharaOverlay_${VERSION}.tipa"
