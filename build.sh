#!/bin/sh
# Build CharaOverlay2.tipa with Xcode (macOS only).
# Adapted from TrollSpeed's build.sh (Lessica, MIT License).
set -eu

cd "$(dirname "$0")"

if [ -z "${VERSION:-}" ]; then
  VERSION=$(grep -m1 'MARKETING_VERSION' CharaOverlay.xcodeproj/project.pbxproj | sed -E 's/.*= *([^;]+);.*/\1/')
fi
VERSION="${VERSION:-1.0}"
echo "Using version: $VERSION"
xcodebuild -version || true

# Generate placeholder icons if binary assets are absent (not in repo).
python3 - <<'PY'
import os, struct, zlib
def png(path, size, rgb):
    if os.path.exists(path):
        return
    os.makedirs(os.path.dirname(path), exist_ok=True)
    raw = b''.join(b'\x00' + bytes(rgb) * size for _ in range(size))
    def chunk(tag, data):
        c = struct.pack('>I', len(data)) + tag + data
        return c + struct.pack('>I', zlib.crc32(tag + data) & 0xffffffff)
    data = (b'\x89PNG\r\n\x1a\n'
            + chunk(b'IHDR', struct.pack('>IIBBBBB', size, size, 8, 2, 0, 0, 0))
            + chunk(b'IDAT', zlib.compress(raw))
            + chunk(b'IEND', b''))
    open(path, 'wb').write(data)
png('supports/Assets.xcassets/AppIcon.appiconset/AppIcon.png', 1024, (120, 180, 255))
png('Resources/icon.png', 180, (120, 180, 255))
PY

rm -rf CharaOverlay2.xcarchive
PACKAGES_DIR="${PACKAGES_DIR:-packages}"
mkdir -p "$PACKAGES_DIR"

# Capture the full log; on failure print the error lines and the tail
# so the cause is visible in the CI step log without downloading it.
set +e
xcodebuild clean archive \
  -scheme CharaOverlay \
  -project CharaOverlay.xcodeproj \
  -configuration Release \
  -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  -archivePath CharaOverlay2 \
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
  # Include linker diagnostics: "Undefined symbols" block + following
  # symbol lines + ld: lines, so the cause is readable via annotations.
  awk '/error:|Undefined symbols|symbol\(s\) not found|^ld:|clang: error/ {print; if (/Undefined symbols/) n=25; next} n>0 {print; n--}' build.log | head -60 | while IFS= read -r line; do
    esc=$(printf '%s' "$line" | sed 's/%/%25/g')
    echo "::error::$esc"
  done || true
  echo "===== last 200 lines of build.log =====" >&2
  tail -n 200 build.log >&2
  exit "$STATUS"
fi
tail -n 20 build.log

APP="CharaOverlay2.xcarchive/Products/Applications/CharaOverlay2.app"
if [ ! -d "$APP" ]; then
  echo "error: $APP not found" >&2
  find CharaOverlay2.xcarchive -maxdepth 4 -print >&2 || true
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
ldid -Ssupports/entitlements.plist "$APP/CharaOverlay2"

rm -rf Payload
mkdir Payload
cp -R "$APP" Payload/
zip -qr "$PACKAGES_DIR/CharaOverlay2_${VERSION}.tipa" Payload
rm -rf Payload

echo "Built $PACKAGES_DIR/CharaOverlay2_${VERSION}.tipa"
ls -lh "$PACKAGES_DIR"/

# Build the separate ScreenTranslate app into the same packages dir.
if [ -d translate-app ]; then
  echo "===== Building ScreenTranslate ====="
  ROOT_PACKAGES="$(pwd)/packages"
  (cd translate-app && VERSION= PACKAGES_DIR="$ROOT_PACKAGES" bash ./build.sh)
  ls -lh packages/
fi

# Build the separate LiveWallpaperLoop app into the same packages dir.
if [ -d live-wallpaper-app ]; then
  echo "===== Building LiveWallpaperLoop ====="
  ROOT_PACKAGES="$(pwd)/packages"
  (cd live-wallpaper-app && VERSION= PACKAGES_DIR="$ROOT_PACKAGES" bash ./build.sh)
  ls -lh packages/
fi

# Build the separate MangaRef app into the same packages dir.
if [ -d mangaref-app ]; then
  echo "===== Building MangaRef ====="
  ROOT_PACKAGES="$(pwd)/packages"
  (cd mangaref-app && VERSION= PACKAGES_DIR="$ROOT_PACKAGES" bash ./build.sh)
  ls -lh packages/
fi
