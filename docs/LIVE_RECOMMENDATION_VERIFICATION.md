# DJ NB native live recommendation test build

## Scope and limitations

- Automatically reads Serato DJ Pro 4.0.0+ only through macOS Accessibility
  when the app exposes explicit two-deck groups, title/artist and confirmed
  transport controls. Both transports playing, ambiguity, missing artist,
  incomplete/unsupported AX tree, or unavailable permission mean no reference.
- Opt-in experimental visual fallback on macOS 14+ **only for 4.0.0
  vertical, horizontal and extended two-deck layouts**. Requires Screen Recording permission via a user
  click, identifies a unique large Serato window, uses ScreenCaptureKit
  window-only single screenshots, OCRs only the upper controls; captures are
  ephemeral and never transmitted or saved. Local mode identification combines
  a toolbar label with two symmetric SYNC anchor positions. Distinct layout
  profiles localize each song header and verify the actual right-pointing Play
  glyph plus its theme-relative accent, rather than relying on a fixed platter
  location. Three consistent observations of verified title/artist and control
  state are required; visible elapsed/remaining clocks corroborate but need not
  be visible if the Play control is positively identified. Contradictory clocks,
  both active controls, unreadable identities and uncertain geometry fail closed.
  The three Play glyph positions and inactive colors were checked against real
  screenshots; stock/red live behavior and macOS capture/OCR still need device tests.
- Never substitutes history or manual track names for verified live transport.
  Both decks playing is not a statement about mixer output; safe result is
  “both playing / ambiguous.” Recommendation table clears when not verified.
- Search first copies title to the local clipboard following the user's action.
  It then attempts to identify the actual library search field, verify its
  ownership, scope “All”, frontmost Serato process, writable AX value, and focus;
  only then may set that exact field's AX value. When AX identification fails,
  a documented Serato 4.0.0 Ctrl+F shortcut may be sent only to the confirmed
  frontmost Serato standard main window/PID; field, scope and focus are rechecked.
  If still unverified, leave the title copied for manual paste.
  No synthetic global keyboard/mouse events or blind text insertion, no load, playback, track color,
  music tag or library DB writes. Viewing the full-screen panel never activates
  Serato or sends input.
- Native NSPanel is nonactivating, draggable, opacity 30–100%, pinnable,
  shrinks to NB circle, and uses all-Spaces/full-screen-auxiliary flags. It
  needs an actual fullscreen/Stage Manager test on the user's Mac.
- Offline AST embeddings are prepared in the existing helper (library
  preparation only, no live/manual/history controls when opened by native
  page). The live worker reads DJ NB's own cache, requires a unique local
  exact title + artist and an unchanged file fingerprint (only a verified visual
  identity with one explicit terminal ellipsis can match a sufficiently long
  unique metadata prefix, while the other field matches exactly); ranks BPM, harmonic
  compatibility, genre, relative intensity and optional AST audio similarity.
  No inference during shows. Rule-only matches are visibly labeled. Score
  is a heuristic, not a success probability or a proven emotion classifier.
  Recent history contributes at most +3 to already compatible candidates with
  base score >= 60 and known compatible BPM; never determines the active track.
- Future versions may expose the same AX capabilities but are not certified.

Official Serato reference: [Ctrl+F global library search](https://support.serato.com/hc/en-us/articles/227625968-Navigating-and-Managing-Your-Library), [keyboard shortcuts](https://support.serato.com/hc/en-us/articles/233087008-Keyboard-Shortcuts).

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
   Recording if desired and relaunch if macOS requests this. In both stock
   and red-themed vertical, horizontal and extended two-deck layouts, repeat
   steps 2 and 3, switching mode during playback and testing truncated artists. No recommendation
   is a safe unsupported outcome, not passing actual integration. Calibrate
   detection from actual AX or visual observations before promising support.
5. In actual full-screen Serato, open/pin the native overlay and verify
   it stays above Serato without switching Spaces or intercepting playback
   keyboard input. Drag, reduce opacity, collapse to circle and expand.
6. Click Copy & Search in the overlay. Confirm exact title was copied;
   search must only update the actual Serato “All” field when AX verification
   passed. Check documented Ctrl+F fallback without unverified typing. If
   unavailable, explicitly reports copy-only and user pastes
   manually. Test a different active crate, read-only search, and no
   automatic load/play. Inspect that both deck transport states and original
   library metadata remain unchanged.
7. Test 4.0.1+ separately before claiming native support. Repeat with changed
   screen scaling/Serato theme; unsupported modes should fail closed.
