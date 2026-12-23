#!/usr/bin/env bash
# Build and install a local, unsigned-for-distribution macOS toolkit.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ "$(uname -s)" == Darwin ]] || { echo "macOS 13+ is required" >&2; exit 1; }
PYTHON="${PYTHON:-python3}"
"$PYTHON" -c 'import sys, tkinter; assert sys.version_info >= (3, 10), "Python 3.10+ required"; print("Python/Tk OK")'
for cmd in ffmpeg ffprobe; do
  if ! command -v "$cmd" >/dev/null && [[ ! -x "/opt/homebrew/bin/$cmd" && ! -x "/usr/local/bin/$cmd" ]]; then
    echo "Please install FFmpeg first: brew install ffmpeg" >&2
    exit 1
  fi
done
# Keep the legacy runtime path for compatibility with installed SHADY DJ builds.
RUNTIME="$HOME/Library/Application Support/SHADY DJ/FlowRuntime"
"$PYTHON" -m venv "$RUNTIME"
"$RUNTIME/bin/python" -m pip install -r Flow/requirements.txt
if [[ "${1:-}" == "--ai" ]]; then
  "$RUNTIME/bin/python" -m pip install -r Flow/requirements-ai.txt
fi
bash scripts/build-app.sh
echo "Ready: open \"$PWD/dist/DJ NB.app\""
echo "Drag this app into Applications if desired. Keep the FlowRuntime folder."
open "$PWD/dist/DJ NB.app"
