# SHADY SKIN 0.1.0

An MIT-licensed, Chinese-first macOS visual theme studio targeting Serato DJ Pro 4.x users. English UI is available from the sidebar.

**This is a standalone editor, not a native Serato skin modifier.** No supported third-party native wallpaper API has been verified. The preview is original, illustrative and disconnected from Serato.

## Features

- Workspace, left/right deck, signal, crates and track-library backgrounds.
- Independent full-record images for each deck, with opacity, zoom and positioning.
- Accent color, optional animated record preview, portable self-contained `.shadyskin` JSON themes.
- Save/import/export; restore studio defaults and previous snapshots. Automatic local backups precede replacements.
- Read-only Serato installation metadata and candidate resource-name diagnostics.
- No dependencies, network requests, hardware/audio changes, injection or modifications to Serato.

## Build on a Mac

Target: macOS 13+, Xcode 15+ / Swift 5.9+.

```bash
swift run SHADY-SKIN
swift test
./scripts/build-app.sh
open "dist/SHADY SKIN.app"
```

Optional: `./scripts/build-dmg.sh`. Local build scripts sign only the newly built SHADY SKIN app ad hoc; they do not notarize it or change system security. The source has not yet been compiled or run on a Mac. See the Chinese README for full setup, data limits, restore behavior and GitHub publishing steps.

Local state: `~/Library/Application Support/SHADY SKIN/`. History files are never removed automatically. Back up that folder before manually deleting files. Imports contain embedded normalized PNG data; no remote asset references or archive extraction.

License: MIT. Not affiliated with Serato. No Serato software, artwork or proprietary UI resources included.
