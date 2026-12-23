#!/bin/bash
# Builds TouchBarLayers.app into build/. Only swiftc from Xcode, no dependencies.
#
# The app is built for this Mac's chip, detected automatically:
#   Apple Silicon → arm64, Intel → x86_64
# TBL_ARCH overrides it: arm64 | x86_64 | universal (both, for release downloads).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/TouchBarLayers.app"
MIN_OS=15.0
. "$ROOT/scripts/arch.sh"

ARCH="${TBL_ARCH:-$(host_arch)}"
case "$ARCH" in
  arm64|x86_64) ARCHS="$ARCH" ;;
  universal) ARCHS="arm64 x86_64" ;;
  *) echo "Unknown TBL_ARCH '$ARCH' (use arm64, x86_64 or universal)" >&2; exit 2 ;;
esac

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$ROOT/app/Info.plist" "$APP/Contents/Info.plist"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
SLICES=()
for a in $ARCHS; do
  swiftc -O -target "$a-apple-macos$MIN_OS" "$ROOT"/app/Sources/*.swift -o "$TMP/TouchBarLayers-$a"
  SLICES+=("$TMP/TouchBarLayers-$a")
done
if [ "${#SLICES[@]}" -gt 1 ]; then
  lipo -create "${SLICES[@]}" -output "$APP/Contents/MacOS/TouchBarLayers"
else
  cp "${SLICES[0]}" "$APP/Contents/MacOS/TouchBarLayers"
fi

codesign --force --sign - "$APP" >/dev/null
echo "$APP"
