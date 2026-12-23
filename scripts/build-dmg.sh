#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
# Full AI installer by default; use "base" for a smaller metadata-classification build.
bash scripts/build-standalone.sh "${1:-full}"
