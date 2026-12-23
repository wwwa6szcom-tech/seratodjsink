# DJ NB · 0.2.0-alpha

A free MIT-licensed macOS toolkit, with a native SwiftUI hub and two independent modules: SKIN (formerly SHADY SKIN: theme design, backup/restore) and FLOW (formerly SHADY FLOW: local library and next-track suggestions). [Chinese README](README.md) · [Original theme documentation](docs/SHADY-SKIN-README_EN.md).

## Install from DMG (Apple Silicon, no Terminal)

Open [GitHub Actions](https://github.com/wwwa6szcom-tech/seratodjsink/actions), select the latest successful package workflow, and download its **DJ-NB-AppleSilicon-full-DMG** artifact. Unzip and mount the DMG; drag DJ NB.app to Applications. It includes the Python/Tk/NumPy runtime, FFmpeg, FFprobe and the optional offline AST inference runtime and weights. The base variant omits the optional AI dependencies; metadata classification and ordinary audio analysis still work. A build that has not succeeded does not have a downloadable artifact.

These are ad-hoc signed alpha packages, not notarized. Verify the source and SHA-256. Do not disable macOS security. Native Serato integration and actual hardware operation remain experimental.

## Developer source install

Target: macOS 13+, Xcode 15+, Python 3.10–3.12 with Tk (python.org recommended), FFmpeg. Clone the integration branch. Install FFmpeg via Homebrew if needed.

```bash
git clone -b integration/shady-dj https://github.com/wwwa6szcom-tech/seratodjsink.git
cd seratodjsink
brew install ffmpeg
bash scripts/install.sh
```

The script builds and opens `dist/DJ NB.app`; the DMG output is `DJ-NB.dmg`. The legacy SHADY SKIN and SHADY DJ Application Support paths are deliberately retained for themes, backups, library cache and the Python runtime. Move the app to Applications if desired. Use `PYTHON=/path/to/python3.12` to select a Tk-enabled interpreter. The source-only build-app.sh output requires local Python and FFmpeg. build-dmg.sh and the package workflow instead create self-contained native DMGs. No sudo, no security-setting changes, no Serato modifications. Builds are ad-hoc signed, not notarized.

## Features

- Original six-region theme backgrounds and separate full left/right record images; export, import, history and reset with backup before restore. Existing SHADY SKIN data directory retained.
- Open Smart mixing / live in the native hub. Scan folders or import a Serato database, classify genre from tags/library/folder metadata, obtain tagged BPM/key or audio estimates, and correct local cache values.
- Rank suggestions by tempo, Camelot relationships, style and intensity; adjust BPM tolerance, smooth/build/crossover, half/double BPM and skip played.
- Pin an independent overlay showing top candidates, copy the title or artist + title to clipboard, paste into Serato. Double-click recommendations to copy title; confirm transitions manually.
- Optional local AudioSet AST genre model: see Chinese README for setup commands. No music upload; model weights are not included. Classification and scores are estimates, not confidence guarantees.
- English/Chinese main interfaces; some diagnostics and source labels remain bilingual or Chinese.

## Important limitations

Theme preview is **not** a native Serato skin; application patching is not implemented. Serato 4.x SQLite import is a best-effort read-only adapter; history polling is experimental and may lag or fail, not real-time deck or mixer state. Streaming/DRM tracks and every external-drive schema are not guaranteed. Overlay focus/fullscreen behavior and actual Apple Silicon/macOS/Serato hardware operation still require testing. Manual reference selection works without live integration.

## Tests

```bash
cd Flow
python3 -m unittest discover -s tests -v
cd ..
swift test
bash scripts/build-app.sh
```

See [integration notes](docs/INTEGRATION.md). Existing SHADY SKIN source, original license and history retained. Independent project, not affiliated with Serato.
