#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
bash scripts/build-app.sh
test -d "dist/SHADY DJ.app"
hdiutil create -ov -format UDZO -volname "SHADY DJ" -srcfolder "dist/SHADY DJ.app" "dist/SHADY-DJ-0.2.0-alpha.dmg"
echo "Built: dist/SHADY-DJ-0.2.0-alpha.dmg (local Flow runtime required)"
