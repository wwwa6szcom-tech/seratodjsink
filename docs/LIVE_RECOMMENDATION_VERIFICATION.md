# DJ NB native live recommendation test build

## Scope and limitations

- Automatically reads Serato DJ Pro 4.0.0+ only through macOS Accessibility
  when the app exposes explicit two-deck groups, title/artist and confirmed
  transport controls. Both transports playing, ambiguity, missing artist,
  incomplete/unsupported AX tree, or unavailable permission mean no reference.
- Opt-in experimental visual fallback on macOS 14+ **only for 4.0.0 stock
  extended two-deck layout**. Requires Screen Recording permission via a user
  click, identifies a unique large Serato window, uses ScreenCaptureKit
  window-only single screenshots, OCRs only the upper controls; captures are
  ephemeral and never transmitted or saved. Requires a stock-blue active
  control, consistent title/artist and two plausible monotonic timer changes
  across three observations; stopped/empty other deck similarly requires
  consistent inactive state. Theme changes or alternate layouts can be refused.
  This has not yet been calibrated or demonstrated against actual Serato.
- Never substitutes history or manual track names for verified live transport.
  Both decks playing is not a statement about mixer output; safe result is
  “both playing / ambiguous.” Recommendation table clears when not verified.
- Search first copies title to the local clipboard following the user's action.
  It then attempts to identify the actual library search field, verify its
  ownership, scope “All”, frontmost Serato process, writable AX value, and focus;
  only then may set that exact field's AX value. If any check fails, copy only.
  No synthetic global keyboard/mouse events, no load, playback, track color,
  music tag or library DB writes. Viewing the full-screen panel never activates
  Serato or sends input.
- Native NSPanel is nonactivating, draggable, opacity 30–100%, pinnable,
  shrinks to NB circle, and uses all-Spaces/full-screen-auxiliary flags. It
  needs an actual fullscreen/Stage Manager test on the user's Mac.
- Offline AST embeddings are prepared in the existing helper (library
  preparation only, no live/manual/history controls when opened by native
  page). The live worker reads DJ NB's own cache, requires a unique local
  exact title + artist and an unchanged file fingerprint, ranks BPM, harmonic
  compatibility, genre, relative intensity and optional AST audio similarity.
  No inference during shows. Rule-only matches are visibly labeled. Score
  is a heuristic, not a success probability or a proven emotion classifier.
- Future versions may expose the same AX capabilities but are not certified.

## Manual test plan (the user's 4.0.0 Mac, outside any live show)

1. Install and open test DMG, AI page. Existing local cache count is real;
   no recommendations until a uniquely verified active deck. Prepare local
   Serato library and AST index if necessary; stop and close preparation.
2. Open Serato with a local song whose title + artist are in the prepared
   library; Deck 1 playing, Deck 2 stopped. Grant macOS Accessibility only
   if desired. Enable live detection; check Deck 1 identity and intended
   recommendation for Deck 2. Pause Deck 1; verify no stale recommendation.
3. Test Deck 2 playing / Deck 1 stopped. Test both playing: clear
   recommendations rather than invent the main deck. Try missing/unindexed
   music and duplicate title+artist; must show an explicit status.
4. If AX is unavailable, enable experimental visual fallback, grant Screen
   Recording if desired and relaunch if macOS requests this. In original
   skin/extended two-deck layout, repeat steps 2 and 3. No recommendation
   is a safe unsupported outcome, not passing actual integration. Calibrate
   detection from actual AX or visual observations before promising support.
5. In actual full-screen Serato, open/pin the native overlay and verify
   it stays above Serato without switching Spaces or intercepting playback
   keyboard input. Drag, reduce opacity, collapse to circle and expand.
6. Click Copy & Search in the overlay. Confirm exact title was copied;
   search must only update the actual Serato “All” field when AX verification
   passed. If unavailable, explicitly reports copy-only and user pastes
   manually. Test a different active crate, read-only search, and no
   automatic load/play. Inspect that both deck transport states and original
   library metadata remain unchanged.
7. Test 4.0.1+ separately before claiming native support. Repeat with changed
   screen scaling/Serato theme; unsupported modes should fail closed.
