#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "$(uname -s)" != Darwin ]]; then
  echo "This script requires macOS and Xcode 15+." >&2
  exit 1
fi
swift build -c release
BIN="$(swift build -c release --show-bin-path)/SHADY-SKIN"
test -x "$BIN"
APP="$PWD/dist/SHADY SKIN.app"
mkdir -p "$APP/Contents/MacOS"
install -m 755 "$BIN" "$APP/Contents/MacOS/SHADY-SKIN"
cp Resources/Info.plist "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist"
# Sign OUR newly built app only. Never modify Serato or system security settings.
codesign --force --sign - "$APP"
codesign --verify --strict "$APP"
echo "Built: $APP"
