#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
bash scripts/build-app.sh
test -d "dist/DJ NB.app"
hdiutil create -ov -format UDZO -volname "DJ NB" -srcfolder "dist/DJ NB.app" "dist/DJ-NB.dmg"
echo "Built: dist/DJ-NB.dmg (local Flow runtime required)"
