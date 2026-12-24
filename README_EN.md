# DJ NB 0.3.9 · Feature Test · by: ACKARY

**0.3.9 device regression test:** newest per-deck load event survives orphaned open records, independent visible channel signal (not external mixer master output), Control-F first library search, fixed back navigation and directional transition scoring. Added independent click-through visual overlay beta with protected background pixels, detectable platter outer rings, guarded accent coloring, and automatic hide when unsafe. Standalone native skin initialization remains unsupported. Live device acceptance is still required.

A free, MIT-licensed, local-first DJ control room for macOS, with Simplified Chinese and English. This is a development build awaiting packaging and hardware qualification.

[简体中文](README.md) · [Test plan](docs/V034_ADVANCED_TEST_PLAN.md) · [Native adapter capabilities](docs/NATIVE_SKIN_CAPABILITIES.md) · [Audio AI design](docs/AI_CONTENT_RECOMMENDATION.md)

## SKIN

The prepared-layout adapter on Serato DJ Pro 4.0.0 detects external PNG image references. A hardware experiment on an already prepared layout verified that a newly generated wallpaper appears in the actual Serato window after normal restart, and the original was restored byte-for-byte; the app executable and resource packs were unchanged.

This is not a fresh-install bootstrap. It only replaces explicitly selected external PNGs after quitting Serato and the layout preparation tool, with backup and restoration. Detect & Repair diagnoses missing references and recovers only verified referenced assets or interrupted transactions; it cannot initialize a fresh stock install. A one-time local profile workflow captures visibly confirmed stock, then after one successful third-party preparation captures the two known active image-reference anchors. It can restore those exact same-machine/same-build snapshots without rerunning the preparation tool, subject to hardware verification. No cache code is generated or edited, and no app bundle, music, accounts, or playback are changed. Shared platter replacement is experimental, and native independent left/right and logo replacement are unverified. The redesigned studio defaults to a local stock-layout preview, with wallpaper strengths for two regions, individual platter zoom/pan and a UI/platter readout accent preview that never recolors track tags or harmonic key codes. Those preview features do not establish native support. Restore of the prepared layout returns only assets modified by DJ NB, not factory Serato settings. Later 4.x versions require separately validated capabilities.

## FLOW

Local audio feature analysis and content-based audio embedding similarity, alongside BPM, harmonic key, genre, energy and half/double tempo rules. No previous plays are required. Confirmed recent history is optional and adds at most three points to suitable candidates; it never establishes live playback. Rule fallback is labeled. Incremental analysis, offline AST model in Full AI, native compact performance panel, transparency and collapsed circle. Calibrated vertical, horizontal and extended two-deck observation and copy-to-search require verified context; otherwise show unavailable or copy complete track title and artist only. Real macOS fullscreen/Spaces, deck monitoring and search behavior require manual qualification. Four scrollable categories (AI, historical transitions, new within 15 days, and long unplayed with known history) with up to 72 results per category, 12 per page. Lightweight resident ranking and direct SQLite deck observation reduce live CPU load. No upload of music, automatic playback, or modification of the source library.

On first launch, approve detected music folders via a native authorization wizard. Serato list metadata imports directly, never recursively scans folders; automatic refresh at app or Serato launch. Audio analysis runs in local, pausable batches outside performance. Current open session records identify loaded decks, not playback itself. See [library import](docs/LIBRARY_IMPORT.md).

## Build / install

The Full AI Apple Silicon candidate is built on the pinned macOS 26.1 Codemagic image, with its runtime, FFmpeg, and model bundled; do not claim support for older versions until tested. Use a successful build's DMG and SHA-256, drag DJ NB into Applications, and launch. Ad hoc signing is not notarization. Do not disable system security. The feature-test build does not yet require activation. No release until verified; test on real hardware offstage.

```sh
cd Flow && python3 -m unittest discover -s tests -v && cd ..
swift test
bash scripts/build-dmg.sh full
```

MIT. No Serato software, proprietary third-party theme engine or third-party images are distributed. Not affiliated with Serato.

0.3.8 adds visible evidence-aware genre tags, staged initial matching before history enrichment, independent light/dark appearances, local artwork, a resizable overlay, played-session records and an opt-in DJM-S11 MIDI route monitor. Physical output and live latency still require on-device qualification.
