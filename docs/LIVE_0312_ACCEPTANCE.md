# DJ NB 0.3.12 — automatic deck acceptance

Based on controlled real-device reproduction: both deck identities resolved, one deck visibly playing, other paused; starting the second and pausing the first changed the active control and channel/master indicators, but the prior app repeatedly reset OCR evidence and returned zero results. Returning from a manual selection could also temporarily show the wrong stale reference.

Acceptance on a quiet/offstage Serato DJ Pro 4.0.0 installation:
1. In the verified Offline session, enable automatic detection and screen permissions. With both loaded and paused, no new automatic reference. Start only left; expect automatic Deck 1 and nonempty compatible recommendations without selecting it manually. Start right without stopping left; retain left unless independently verified mixer evidence authorizes a handoff.
2. Pause left, leave right playing; expect automatic Deck 2 followed by fresh recommendations. Reverse direction. Change one loaded track without playing it; that alone must not trigger a new reference. Pause both; no new currently-playing claim.
3. While playing, cover the numeric timer momentarily with the platter pointer, use a custom color skin, resize and switch layouts. A failed clock OCR frame should not remove the last verified same-load recommendation, and the UI must distinguish retained reference from a confirmed active transport.
4. Choose the wrong manual deck, then return to Auto; it must clear the manual recommendation instead of reusing it as automatically confirmed.
5. Repeat with S11 connected. A hardware play marker is only provisional; verify physical channel/crossfader routing separately, including silence versus pre-fader cue. Do not claim speaker output when unavailable.
6. Verify the recommendation handler is responsive, no high-load analysis during playback, and source-library records are never modified by DJ NB.

A candidate is not field-accepted until actual left/right playback and handoff above pass. This change does not implement native skin initialization, automatically choose or load any song, or modify Serato or its audio files.
