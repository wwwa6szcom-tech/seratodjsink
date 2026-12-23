# DJ NB · Next Alpha

A free, MIT-licensed, local-first DJ control room for macOS, with Simplified Chinese and English. This is a development build awaiting packaging and hardware qualification.

[简体中文](README.md) · [Acceptances](docs/NEXT_BUILD_ACCEPTANCE.md) · [Audio AI design](docs/AI_CONTENT_RECOMMENDATION.md)

## SKIN

The prepared-layout adapter on Serato DJ Pro 4.0.0 detects external PNG image references. A hardware experiment on an already prepared layout verified that a newly generated wallpaper appears in the actual Serato window after normal restart, and the original was restored byte-for-byte; the app executable and resource packs were unchanged.

This is not a fresh-install bootstrap. It only replaces explicitly selected external PNGs after quitting Serato and the layout preparation tool, with backup and restoration. It does not patch cache bytecode, change the app bundle, music, accounts, or playback. Shared platter replacement is experimental, and native independent left/right and logo replacement are unverified. The studio editor remains independent with region and record previews, imports, exports, and studio history. Restore of the prepared layout returns only assets modified by DJ NB, not factory Serato settings.

## FLOW

Local audio feature analysis and content-based audio embedding similarity, alongside BPM, harmonic key, genre, energy and half/double tempo rules. No previous plays are required. Rule fallback is labeled. Incremental analysis, offline AST model in Full AI, expandable compact recommendation window, and copy-to-search. Real macOS fullscreen/Spaces and active-deck monitoring behavior remain to be verified. No upload of music, automatic playback, or modification of the source library.

## Build / install

The Full AI Apple Silicon candidate is built on the pinned macOS 26.1 Codemagic image, with its runtime, FFmpeg, and model bundled; do not claim support for older versions until tested. Use a successful build's DMG and SHA-256, drag DJ NB into Applications, and launch. Ad hoc signing is not notarization. Do not disable system security. No release until verified; test on real hardware offstage.

```sh
cd Flow && python3 -m unittest discover -s tests -v && cd ..
swift test
bash scripts/build-dmg.sh full
```

MIT. No Serato software, proprietary third-party theme engine or third-party images are distributed. Not affiliated with Serato.
