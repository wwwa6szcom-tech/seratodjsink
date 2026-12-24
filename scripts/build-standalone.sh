#!/usr/bin/env bash
# Developer/CI only. End users drag the produced app from the DMG to Applications.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ "$(uname -s)" == Darwin ]] || { echo "Run this on macOS, not Linux." >&2; exit 1; }
ROOT="$PWD"
MODE="${1:-base}"
[[ "$MODE" == base || "$MODE" == full ]] || { echo "Use base or full" >&2; exit 2; }
# Select the verified framework explicitly. Contributors can override PYTHON
# with an absolute Python 3.12 executable; never search PATH for a fallback.
PYTHON="${PYTHON:-/Library/Frameworks/Python.framework/Versions/3.12/bin/python3.12}"
[[ "$PYTHON" == /* && -x "$PYTHON" ]] || { echo "Set PYTHON to an absolute Python 3.12 executable with Tk support." >&2; exit 1; }
WORK="$ROOT/.packaging"
# --clear below is limited to the build output, never a symlink or user venv.
[[ ! -L "$WORK" && ! -L "$WORK/venv" ]] || { echo "Refusing symlinked packaging directory" >&2; exit 1; }
mkdir -p "$WORK"
unset PYTHONHOME PYTHONPATH __PYVENV_LAUNCHER__ VIRTUAL_ENV TCL_LIBRARY TK_LIBRARY MACOSX_DEPLOYMENT_TARGET
"$PYTHON" -I -c 'import platform,sys,tkinter; print("Build interpreter:",sys.executable,sys.version,platform.machine(),"Tcl",tkinter.Tcl().eval("info patchlevel"),"Tk",tkinter.TkVersion); assert sys.version_info[:2]==(3,12)'
# Run the two stages independently to expose the real bootstrap error rather
# than venv hiding the ensurepip subprocess's stderr. No network for ensurepip.
"$PYTHON" -I -m venv --clear --without-pip "$WORK/venv"
PY="$WORK/venv/bin/python"
"$PY" -I -c 'import sys, pathlib, ensurepip; print("venv:",sys.executable,"base:",sys.base_prefix,"bundled pip:",ensurepip.version()); assert sys.prefix!=sys.base_prefix and pathlib.Path(sys.prefix).resolve()==pathlib.Path(sys.argv[1]).resolve()' "$WORK/venv"
if ! "$PY" -I -m ensurepip --upgrade --default-pip --verbose; then
  echo "venv created; bundled ensurepip failed above (no fallback used)." >&2
  "$PY" -I -c 'import sys,sysconfig,ensurepip; print("base:",sys.base_prefix,"prefix:",sys.prefix,"platform:",sysconfig.get_platform(),"bundled pip:",ensurepip.version())' || true
  exit 1
fi
"$PY" -I -m pip --version
# Deployment target affects native extensions; don't inject it into bootstrap.
export MACOSX_DEPLOYMENT_TARGET=13.0
"$PY" -I -m pip install --upgrade pip
"$PY" -m pip install -r Flow/requirements.txt 'pyinstaller>=6.13,<7'
EXTRA=()
if [[ "$MODE" == full ]]; then
  "$PY" -m pip install -r Flow/requirements-ai.txt
  "$PY" - <<'PY'
from huggingface_hub import snapshot_download
snapshot_download(repo_id="MIT/ast-finetuned-audioset-10-10-0.4593",local_dir=".packaging/AIModel",
                  allow_patterns=["config.json","preprocessor_config.json","model.safetensors","README.md","LICENSE*"])
PY
  rm -rf "$WORK/AIModel/.cache"
  EXTRA=(--collect-data transformers --collect-submodules transformers.models.audio_spectrogram_transformer
    --hidden-import transformers.models.auto --hidden-import transformers.models.audio_spectrogram_transformer.modeling_audio_spectrogram_transformer
    --hidden-import transformers.models.audio_spectrogram_transformer.feature_extraction_audio_spectrogram_transformer
    --recursive-copy-metadata transformers --copy-metadata torch --copy-metadata safetensors)
else
  EXTRA=(--exclude-module torch --exclude-module transformers)
fi
test -x "$WORK/tools/ffmpeg" && test -x "$WORK/tools/ffprobe" || bash scripts/build-ffmpeg.sh
"$PY" -m PyInstaller --noconfirm --clean --onedir --windowed --name 'DJ NB Flow' \
    --osx-bundle-identifier org.shadyskin.studio.flow --target-architecture "$(uname -m)" \
    --distpath "$WORK/frozen" --workpath "$WORK/build" --specpath "$WORK" \
    --paths "$ROOT/Flow" --add-binary "$WORK/tools/ffmpeg:." --add-binary "$WORK/tools/ffprobe:." \
    "${EXTRA[@]}" "$ROOT/Flow/main.py"
HELPER="$WORK/frozen/DJ NB Flow.app"
test -x "$HELPER/Contents/MacOS/DJ NB Flow"
if [[ "$MODE" == full ]]; then
  ditto "$WORK/AIModel" "$HELPER/Contents/Resources/AIModel"
fi
# The source of the separate LGPL tools is distributed alongside in the DMG.
mkdir -p "$HELPER/Contents/Resources/ThirdParty"
cp "$WORK/tools/"{COPYING.LGPLv2.1,COPYING.LGPLv3,LICENSE.md,ffmpeg-config.h} "$HELPER/Contents/Resources/ThirdParty/"
cp docs/THIRD-PARTY.md "$HELPER/Contents/Resources/ThirdParty/"
# Collect package notices, where available, from the Python distributions.
"$PY" - "$HELPER/Contents/Resources/ThirdParty" <<'PY'
from importlib.metadata import distributions
from pathlib import Path
import shutil,sys
out=Path(sys.argv[1])
for dist in distributions():
    folder=out/(dist.metadata.get("Name","package").replace("/","_"))
    for item in dist.files or []:
        name=item.name.upper()
        if name.startswith(("LICENSE","COPYING","NOTICE")) and dist.locate_file(item).is_file():
            folder.mkdir(exist_ok=True)
            target=folder/("_".join(item.parts[-3:]))
            shutil.copyfile(dist.locate_file(item),target)
PY
codesign --force --deep --sign - "$HELPER"
codesign --verify --deep --strict "$HELPER"
bash scripts/build-app.sh
APP="$ROOT/dist/DJ NB.app"
mkdir -p "$APP/Contents/Helpers"
# Replace only the build output's own helper folder (never installed user data).
if [[ -d "$APP/Contents/Helpers/DJ NB Flow.app" ]]; then
  rm -rf "$APP/Contents/Helpers/DJ NB Flow.app"
fi
ditto "$HELPER" "$APP/Contents/Helpers/DJ NB Flow.app"
codesign --force --sign - "$APP"
codesign --verify --deep --strict "$APP"
# Validate the packaged binary with only the system PATH, a temporary HOME and
# no source-build Python environment. This also detects missing native libraries.
SMOKE_HOME="$(mktemp -d)"
trap 'rm -rf "$SMOKE_HOME"' EXIT
SMOKE=(--self-test)
if [[ "$MODE" == full ]]; then SMOKE+=(--with-ai); fi
env -i HOME="$SMOKE_HOME" PATH="/usr/bin:/bin:/usr/sbin:/sbin" TMPDIR="${TMPDIR:-/tmp}" \
  "$APP/Contents/Helpers/DJ NB Flow.app/Contents/MacOS/DJ NB Flow" "${SMOKE[@]}"
# Verify the frozen native-skin CLI is wired and fails closed in a clean HOME.
# No prepared Serato asset layout is expected on a CI machine.
SKIN_PROBE="$(env -i HOME="$SMOKE_HOME" PATH="/usr/bin:/bin:/usr/sbin:/sbin" TMPDIR="${TMPDIR:-/tmp}" \
  "$APP/Contents/Helpers/DJ NB Flow.app/Contents/MacOS/DJ NB Flow" --native-skin inspect || true)"
"$PY" -c 'import json,sys; v=json.loads(sys.argv[1]); assert isinstance(v.get("ok"),bool); assert v.get("prepared") is False; print("Prepared-skin probe: safe unsupported result")' "$SKIN_PROBE"
# Exercise the real frozen recommendation bridge without loading Serato or a GUI.
LIVE_PROBE="$(env -i HOME="$SMOKE_HOME" PATH="/usr/bin:/bin:/usr/sbin:/sbin" TMPDIR="${TMPDIR:-/tmp}" \
  "$APP/Contents/Helpers/DJ NB Flow.app/Contents/MacOS/DJ NB Flow" --live-recommend --status)"
"$PY" -c 'import json,sys; v=json.loads(sys.argv[1]); assert v["ok"] is True; assert v["count"] == 0 and v["matches"] == [] and v["state"] == "empty"; print("Live bridge probe: empty library, no fabricated results")' "$LIVE_PROBE"
# Verify the newly bundled metadata importer through the real frozen executable.
# Only an isolated empty folder is authorized; no user data is read or uploaded.
mkdir -p "$SMOKE_HOME/test-music"
LIBRARY_BIN="$APP/Contents/Helpers/DJ NB Flow.app/Contents/MacOS/DJ NB Flow"
LIBRARY_PROBE="$(env -i HOME="$SMOKE_HOME" PATH="/usr/bin:/bin:/usr/sbin:/sbin" TMPDIR="${TMPDIR:-/tmp}" "$LIBRARY_BIN" --library-import status)"
"$PY" -c 'import json,sys; v=json.loads(sys.argv[1]); assert v["ok"] and v["roots"]==[] and v["count"]==0' "$LIBRARY_PROBE"
LIBRARY_AUTH="$(env -i HOME="$SMOKE_HOME" PATH="/usr/bin:/bin:/usr/sbin:/sbin" TMPDIR="${TMPDIR:-/tmp}" "$LIBRARY_BIN" --library-import authorize --root "$SMOKE_HOME/test-music")"
"$PY" -c 'import json,sys; v=json.loads(sys.argv[1]); assert v["ok"] and len(v["roots"])==1' "$LIBRARY_AUTH"
LIBRARY_SYNC="$(env -i HOME="$SMOKE_HOME" PATH="/usr/bin:/bin:/usr/sbin:/sbin" TMPDIR="${TMPDIR:-/tmp}" "$LIBRARY_BIN" --library-import sync)"
"$PY" -c 'import json,sys; v=json.loads(sys.argv[1]); assert v["ok"] and v["count"]==0; print("Library import probe: authorized empty music folder")' "$LIBRARY_SYNC"
test -s "$APP/Contents/Resources/AppIcon.icns"
STAGE="$WORK/dmg-$MODE"
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/DJ NB.app"
ln -sfn /Applications "$STAGE/Applications"
cp docs/INSTALL-DMG.txt "$STAGE/安装说明.txt"
mkdir -p "$STAGE/Third-Party-Source"
cp "$WORK/ffmpeg/ffmpeg-7.1.6.tar.xz" "$STAGE/Third-Party-Source/"
cp scripts/build-ffmpeg.sh docs/THIRD-PARTY.md "$STAGE/Third-Party-Source/"
ARCH="$(uname -m)"
DMG="$ROOT/dist/DJ-NB-$ARCH-$MODE.dmg"
hdiutil create -ov -format UDZO -volname "DJ NB" -srcfolder "$STAGE" "$DMG"
hdiutil verify "$DMG"
(cd "$ROOT/dist" && shasum -a 256 "$(basename "$DMG")" > "$(basename "$DMG").sha256")
echo "Built and verified: $DMG"
