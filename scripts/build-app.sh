#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "$(uname -s)" != Darwin ]]; then
  echo "This script requires macOS and Xcode 15+." >&2
  exit 1
fi
swift build -c release
BIN="$(swift build -c release --show-bin-path)/DJ-NB"
test -x "$BIN"
APP="$PWD/dist/DJ NB.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/Flow/shadyflow"
install -m 755 "$BIN" "$APP/Contents/MacOS/DJ-NB"
cp Resources/Info.plist "$APP/Contents/Info.plist"
# Build the approved DJ NB brand icon from its PNG source. This changes only our app bundle.
ICON_WORK="$(mktemp -d)"
trap 'rm -rf "$ICON_WORK"' EXIT
ICONSET="$ICON_WORK/AppIcon.iconset"
mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
  /usr/bin/sips -z "$size" "$size" Resources/AppIcon.png --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
  doubled=$((size * 2))
  /usr/bin/sips -z "$doubled" "$doubled" Resources/AppIcon.png --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
/usr/bin/iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
cp Resources/AppIcon.png "$APP/Contents/Resources/AppIcon.png"
test -s "$APP/Contents/Resources/AppIcon.icns"
cp Flow/main.py "$APP/Contents/Resources/Flow/"
cp Flow/shadyflow/*.py "$APP/Contents/Resources/Flow/shadyflow/"
cp LICENSE "$APP/Contents/Resources/"
plutil -lint "$APP/Contents/Info.plist"
# Sign our own bundle only; never patch or re-sign Serato.
codesign --force --sign - "$APP"
codesign --verify --strict "$APP"
echo "Built: $APP (Flow requires the local runtime installed by scripts/install.sh)"
