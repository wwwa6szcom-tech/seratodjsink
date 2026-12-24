# 0.3.10 live acceptance / 实机验收

The 0.3.9 device reports included unverified playback controls in DVS REL while manual deck selection worked; Control-F selected the global search field but the application stopped before pasting; overlay accent rendering was misregistered above the true selection row. The user will perform real-device acceptance. Do not use the candidate during a live performance before validation.

## Automatic deck and search
- Confirm exact loaded track identity for both decks. Loading a track must not itself trigger a handoff.
- Test INT and DVS REL/ABS physical advance, stop, overlap, reposition/scratch, ending track, and deck handoff with the DJM-S11. Compare automatic mode with manual selection. Signal on software deck is not evidence of physical speaker output; if the actual mixer route is unknown, report it rather than guessing.
- Test vertical, horizontal, extended, windowed, resized and fullscreen. Review speed and background CPU.
- Test Ctrl-F with previously empty/populated query, global scope off/on, both Chinese/English. Verify full literal song title and artist in Serato search box and nonmissing expected result. Ensure fallback never pastes elsewhere.
- Recommendations preserve genre preference, half/double tempo, history-assisted ranking, four categories, and local-only audio analysis.

## Skin
- Visual overlay is not a validated solution and is no longer a user-facing application route.
- Stock initialization is not claimed. Do not write to original Serato when no verified external asset reference is available.
- An already verified prepared-layout asset may be backed up, replaced and restored only with both apps closed; confirm before/after hashes, exact scope and automatic rollback. No claim of factory restore unless verified.
- Preview background/platter/accent changes are independent of native application support.
- Confirm the original program, music, Cue data, accounts and security are untouched. No third-party engine, compiled cache or proprietary resources are distributed.
