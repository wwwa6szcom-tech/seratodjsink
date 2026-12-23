#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
./scripts/build-app.sh
test -d "dist/SHADY SKIN.app"
hdiutil create -ov -format UDZO -volname "SHADY SKIN" -srcfolder "dist/SHADY SKIN.app" "dist/SHADY-SKIN-0.1.0.dmg"
echo "Built: dist/SHADY-SKIN-0.1.0.dmg"
