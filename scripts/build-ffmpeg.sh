#!/usr/bin/env bash
# Builds standalone FFmpeg programs with only system shared-library dependencies.
# LGPL configuration, no external codec libraries or network protocols.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ "$(uname -s)" == Darwin ]] || { echo "macOS required" >&2; exit 1; }
ROOT="$PWD"
WORK="$ROOT/.packaging/ffmpeg"
VERSION=7.1.6
mkdir -p "$WORK" "$ROOT/.packaging/tools"
ARCHIVE="$WORK/ffmpeg-$VERSION.tar.xz"
curl -fL --retry 3 --proto '=https' --tlsv1.2 "https://ffmpeg.org/releases/ffmpeg-$VERSION.tar.xz" -o "$ARCHIVE"
tar -xJf "$ARCHIVE" -C "$WORK"
cd "$WORK/ffmpeg-$VERSION"
export MACOSX_DEPLOYMENT_TARGET=13.0
./configure --disable-autodetect --disable-network --disable-doc --disable-debug \
  --disable-ffplay --disable-shared --enable-static --disable-gpl --disable-nonfree \
  --disable-x86asm --extra-cflags="-mmacosx-version-min=13.0" --extra-ldflags="-mmacosx-version-min=13.0"
make -j"$(sysctl -n hw.logicalcpu)" ffmpeg ffprobe
for cmd in ffmpeg ffprobe; do
  install -m 755 "$cmd" "$ROOT/.packaging/tools/$cmd"
  "$ROOT/.packaging/tools/$cmd" -version
  # Full standalone builds must not link Homebrew or other non-system dylibs.
  otool -L "$ROOT/.packaging/tools/$cmd" | tail -n +2 | awk '{print $1}' | while read -r lib; do
    case "$lib" in /usr/lib/*|/System/Library/*) ;; *) echo "Unexpected shared library: $lib" >&2; exit 1;; esac
  done
done
cp COPYING.LGPLv2.1 COPYING.LGPLv3 LICENSE.md "$ROOT/.packaging/tools/"
cp config.h "$ROOT/.packaging/tools/ffmpeg-config.h"
