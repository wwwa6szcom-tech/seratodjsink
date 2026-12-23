# DJ NB · next build acceptance

This is an Apple Silicon alpha, not an independently proven production DJ tool. Do not label a compiled DMG as a successful performance test.

## Native appearance (prepared Serato DJ Pro 4.0.0 only)

- In a prepared 4.0.0 environment, the installed Serato window rendered a new user-generated PNG when opened normally after a change to the external background asset. The original image was backed up and restored byte-for-byte. The original app executable and primary resources were unchanged.
- The adapter must only read QML cache references and replace explicitly selected external image assets after Serato and the preparation tool are closed. Never patch QML bytecode, the application bundle, account files, or the music library. Reject unsupported versions, unknown/multiple paths, symlinks, foreign modifications, and missing originals.
- One-click restore returns to the image state before DJ NB's first apply; it does not uninstall a third-party prepared layout or reset Serato to factory appearance. A new unprepared installation is not supported by this adapter.
- Shared platter is a discovered candidate, not a verified independent left/right rendering capability. Do not claim that separate Deck backgrounds, separate native vinyl images, or replacing the Serato logo itself are supported. The preview editor remains separate.
- Actual Mac test: choose a distinctly different PNG, apply, open Serato, check background / readable decks / controls / waveforms, quit, restore and confirm original visual appearance. Test shared platter separately and make sure performance controls and sound remain normal before live use.

## FLOW audio-first recommendations

- Full AI build must pass the real bundled AST inference self-test, then open the actual recommendation window on macOS 26.1 without Python/Homebrew/Xcode installed separately.
- Analyze a small, representative library with unfamiliar tracks (no playback history required). Keep music local; compare AI-on and AI-off and show the actual reason for each ranking. Test metadata-free tracks, duplicate/remix tags, variable BPM, half/double time and harmonic mismatches, and an explicit fallback where analysis is unavailable.
- Verify a collection covering HIP-HOP, Trap, R&B, Afrobeats, Latin, Amapiano and neighboring styles. A neural embedding is a similarity signal, not proof of phrase alignment or a perfect transition. Evaluate at least 20 candidate transitions offstage against tempo/key/groove/energy and a human listening judgment. Track on-device initial and incremental index time and memory use; do not force a full library reanalysis while performing.
- Test compact expandable performance window, focus behavior, copy-to-search, Escape / close, and Serato fullscreen on a real macOS desktop. Until verified, do not promise all-Spaces or non-activating behavior.
- Never alter Serato cue points, audio, playback, beat grids or libraries as part of these tests.

## Build and deliver

- Keep pinned macOS 26.1 image (not latest), run all original tests and tests added for AI and prepared skin asset safety, preserve diagnostics on failure, verify DMG checksum.
- Only call the resulting installer a candidate until Mac launch and the two key functional acceptance steps succeed. Full offline model stays bundled.
