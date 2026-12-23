#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "$(uname -s)" != Darwin ]]; then
  echo "This script requires macOS and Xcode 15+." >&2
  exit 1
fi
swift build -c release
BIN="$(swift build -c release --show-bin-path)/SHADY-DJ"
test -x "$BIN"
APP="$PWD/dist/SHADY DJ.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/Flow/shadyflow"
install -m 755 "$BIN" "$APP/Contents/MacOS/SHADY-DJ"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Flow/main.py "$APP/Contents/Resources/Flow/"
cp Flow/shadyflow/*.py "$APP/Contents/Resources/Flow/shadyflow/"
cp LICENSE "$APP/Contents/Resources/"
plutil -lint "$APP/Contents/Info.plist"
# Sign our own bundle only; never patch or re-sign Serato.
codesign --force --sign - "$APP"
codesign --verify --strict "$APP"
echo "Built: $APP (Flow requires the local runtime installed by scripts/install.sh)"
