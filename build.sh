#!/bin/bash
# Builds Muséa.app from the sources in this folder.
#   ./build.sh                 build for this Mac into ./build
#   ARCHS="arm64 x86_64"       build one app for Apple silicon and Intel
#   SIGN_IDENTITY="…"          sign with a certificate instead of ad hoc
set -euo pipefail
cd "$(dirname "$0")"
if [ -n "${GITHUB_ACTIONS:-}" ]; then
  trap 'echo "::error file=build.sh,line=$LINENO::Stopped at: $BASH_COMMAND"' ERR
fi

VERSION="${VERSION:-$(cat VERSION)}"
BUILD="${BUILD:-1}"
ARCHS="${ARCHS:-$(uname -m)}"
OUT="${OUT:-build}"
APP="$OUT/Muséa.app"
WORK="$OUT/work"

rm -rf "$APP" "$WORK"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$WORK/AppIcon.iconset"
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD/" Resources/Info.plist > "$APP/Contents/Info.plist"

echo "Making the icon…"
for n in 16 32 128 256 512; do
  sips -z $n $n Resources/AppIcon.png --out "$WORK/AppIcon.iconset/icon_${n}x${n}.png" >/dev/null
  sips -z $((n * 2)) $((n * 2)) Resources/AppIcon.png --out "$WORK/AppIcon.iconset/icon_${n}x${n}@2x.png" >/dev/null
done
iconutil -c icns "$WORK/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"

parts=()
for arch in $ARCHS; do
  echo "Building Muséa ${VERSION} for ${arch}…"
  if ! xcrun swiftc -O -swift-version 5 -parse-as-library -target "$arch-apple-macos15.0" \
       Sources/*.swift -o "$WORK/Musea-$arch" 2> "$WORK/build-$arch.log"; then
    cat "$WORK/build-$arch.log"
    # Lets GitHub show each compile error next to its line.
    if [ -n "${GITHUB_ACTIONS:-}" ]; then
      grep -E '^[^ ]+\.swift:[0-9]+:[0-9]+: error: ' "$WORK/build-$arch.log" | sort -u | while IFS= read -r line; do
        file="${line%%:*}"; rest="${line#*:}"; ln="${rest%%:*}"; rest="${rest#*:}"; col="${rest%%:*}"
        echo "::error file=${file#$PWD/},line=$ln,col=$col::${line#*error: }"
      done
      tail -n 25 "$WORK/build-$arch.log" | while IFS= read -r line; do echo "::warning::$line"; done
    fi
    exit 1
  fi
  parts+=("$WORK/Musea-$arch")
done
lipo -create "${parts[@]}" -output "$APP/Contents/MacOS/Musea"

if [ -n "${SIGN_IDENTITY:-}" ] && codesign --force --sign "$SIGN_IDENTITY" "$APP"; then
  echo "Signed with the Muséa certificate"
else
  codesign --force --sign - "$APP"
  echo "Signed ad hoc"
fi
codesign --display --requirements - "$APP" 2>&1 | tail -1
rm -rf "$WORK"
echo "Built $APP"
