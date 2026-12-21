#!/bin/sh
# Build CharaOverlay.tipa with Xcode (macOS only).
# Adapted from TrollSpeed's build.sh (Lessica, MIT License).
set -eu

cd "$(dirname "$0")"

VERSION="${VERSION:-1.0}"
echo "Using version: $VERSION"
xcodebuild -version || true

rm -rf CharaOverlay.xcarchive packages
mkdir -p packages

# Capture the full log; on failure print the error lines and the tail
# so the cause is visible in the CI step log without downloading it.
set +e
xcodebuild clean archive \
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
  VALIDATE_PRODUCT=NO \
  IPHONEOS_DEPLOYMENT_TARGET=16.0 \
  > build.log 2>&1
STATUS=$?
set -e

if [ "$STATUS" -ne 0 ]; then
  echo "===== xcodebuild failed (exit $STATUS): error lines =====" >&2
  grep -n "error:" build.log | head -50 >&2 || true
  # Also emit GitHub Actions annotations so errors are readable via API
  grep "error:" build.log | head -30 | while IFS= read -r line; do
    esc=$(printf '%s' "$line" | sed 's/%/%25/g')
    echo "::error::$esc"
  done || true
  echo "===== last 200 lines of build.log =====" >&2
  tail -n 200 build.log >&2
  exit "$STATUS"
fi
tail -n 20 build.log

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
ls -lh packages/
