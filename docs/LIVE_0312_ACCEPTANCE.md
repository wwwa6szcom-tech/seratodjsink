# DJ NB 0.3.12 — automatic deck acceptance

Based on controlled real-device reproduction: both deck identities resolved, one deck visibly playing, other paused; starting the second and pausing the first changed the active control and channel/master indicators, but the prior app repeatedly reset OCR evidence and returned zero results. Returning from a manual selection could also temporarily show the wrong stale reference.

Acceptance on a quiet/offstage Serato DJ Pro 4.0.0 installation:
1. In the verified Offline session, enable automatic detection and screen permissions. With both loaded and paused, no new automatic reference. Start only left; expect automatic Deck 1 and nonempty compatible recommendations without selecting it manually. Start right without stopping left; retain left unless independently verified mixer evidence authorizes a handoff.
2. Pause left, leave right playing; expect automatic Deck 2 followed by fresh recommendations. Reverse direction. Change one loaded track without playing it; that alone must not trigger a new reference. Pause both; no new currently-playing claim.
3. While playing, cover the numeric timer momentarily with the platter pointer, use a custom color skin, resize and switch layouts. A failed clock OCR frame should not remove the last verified same-load recommendation, and the UI must distinguish retained reference from a confirmed active transport.
4. Choose the wrong manual deck, then return to Auto; it must clear the manual recommendation instead of reusing it as automatically confirmed.
5. Repeat with S11 connected, with verified normal deck/channel routing. With both transports advancing, keep Deck 1 in master and Deck 2 headphones-only; overlap briefly, then close Deck 1 and open Deck 2 without pausing either. No switch during cue/overlap and one refresh after the verified handoff. Reverse directions. Repeat in the full-screen overlay. A hardware play marker is only provisional; do not claim speaker output when unavailable. Record hardware and offline results separately.
6. Verify the recommendation handler is responsive, no high-load analysis during playback, and source-library records are never modified by DJ NB.

If recognition fails, use Copy live diagnostics (复制识别诊断) on the main page. The bounded in-memory report contains relative-time transport, meter, output, and anonymous deck revision state, not song titles, paths, screenshots, or absolute times.

A candidate is not field-accepted until actual left/right playback and handoff above pass. This change does not implement native skin initialization, automatically choose or load any song, or modify Serato or its audio files.
