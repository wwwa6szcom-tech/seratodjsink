# DJ NB 0.3.3 native live recommendation verification

## Scope and safety

- **Primary: current open Serato session loaded metadata**, independently
  observed on authorized Serato DJ Pro 4.0.0. The verified running Serato PID,
  owned main window and launch timestamp must match before and after the
  bundled lightweight SQLite read-only snapshot. The newest
  `history_session` must be open (`end_time=-1`), begin during the current
  process launch, and be uniquely current. Only `history_entry` rows for this
  session with `end_time=-1` are loaded deck rows. Actual 4.0.0 testing verified
  that loading creates a row immediately before playback, replacing closes the
  prior row, and ejecting closes it without affecting the other deck.
  Zero open rows for a deck in this verified session means empty. Duplicate,
  unsupported, mismatched, ended or stale sessions/rows are rejected, not
  resurrected from history. `mode=ro` reads the actual WAL (not immutable
  copies), query-only, transaction-consistent, bounded query. No DB writes.
  The exact current open row ID/portable ID support precise local file
  matching; no private track data in tests/docs. No `played` flag is interpreted
  as actual playback: it can be true on a newly loaded track. Current row
  order gives explicitly labelled **last loaded**, even when the observer
  starts after tracks were loaded. Layout and screen permission are not
  prerequisites for current loaded metadata.
- Accessibility remains preferred semantic evidence for actual transport when
  a matching song/deck identity is independently verified; the actual Serato
  AX tree did not expose usable deck identities. No proprietary SNext
  internals, unofficial memory APIs, network playlists or *past playback
  history* are used to identify current deck state.
- Opt-in ScreenCaptureKit/Vision fallback on macOS 14+ uses only the unique,
  large Serato window (PID and application bundle/version verified) and OCR
  only the upper metadata/transport area. Captures stay in memory and are
  not transmitted or saved. User permission is required. It runs separately
  from the current-session metadata poll and cannot delay primary deck state;
  transport supplements DB only for the same verified full title/artist and
  unchanged current event IDs. If OCR fails, loaded state remains available.
- Vertical, horizontal and extended layouts have separate calibrated
  geometry. Whole-window deck OCR and contrast-adjusted, localized control
  OCR are optional: the additional pixel-anchor path localizes the actual
  right-pointing Play and preceding-track glyphs at mode-specific geometry.
  A pair of symmetric play/previous controls identifies a layout independently
  of logo/SYNC OCR; an explicit mode label plus one verified transport row
  can recognize that deck alone. Actual user screenshots across all three
  modes were checked against the glyph shapes and normalized x/y positions.
  This is screenshot validation, not a claim of live macOS OCR success.
- Each deck title/artist (or explicit empty-deck hint) requires two consistent
  observations; independently observed song identity does not require active
  transport. Transport needs stable controls and corroborating clocks when
  visible. Relative accent colour avoids relying on a fixed blue. Both decks
  playing is never interpreted as mixer audibility.
- Automatic recommendation reference is explicitly labelled: uniquely
  confirmed playing transport, positively observed last load, sole loaded
  header, or verified loaded header with the other deck unknown. If both
  initially have song identities and no order/unique playing evidence, the
  user can manually choose an independently verified deck. Current-session row
  order, when proven, supersedes uncertain visual load order. Simultaneous
  changes do not establish relative load order; temporary unreadable headers
  do not mean an eject or load. An ellipsis revealed by a layout change is
  not treated as a new load. Manual choice selects a recommendation reference,
  never operates Serato playback.
- During a layout or recognition gap, the last confirmed reference and
  previous recommendations can remain visible for up to 15 seconds, labelled
  **stale**, not current playback. Stale rows cannot trigger automatic search.
  Fresh contradiction, confirmed ejection, process/session change or expiration
  clears stale state. No fake history-based live identity.
- The offline worker requires a unique local title+artist and unchanged file
  fingerprint. Explicit terminal ellipsis on a positively verified visual
  header can resolve a sufficiently long unique prefix with the other field
  exact; ambiguous versions fail closed. Offline AST audio similarity,
  BPM/harmonic/genre/relative-energy features rank candidates; rule-only rows
  remain labelled. A small bounded recent-history bonus may re-rank only
  compatible candidates; it never supplies the reference identity.
- Copy & Search first copies **title only** to the clipboard. AX automation,
  if verified, searches **title + artist** in the exact Serato all-library
  search field. It verifies frontmost owned Serato process, All scope,
  unique writable field and actual focus before setting its value. On
  4.0.0 only, the official Ctrl+F navigation shortcut may be dispatched
  directly to the confirmed standard focused/main Serato PID, followed by
  fresh AX inspection. If AX is missing or focus/All cannot be verified,
  the user receives explicit copy-only feedback. No blind synthetic typing,
  global event tap input, music loading, playback control, or library writes.
- Native float is nonactivating, pinnable, draggable, opacity adjustable,
  collapsible, with Auto/Deck1/Deck2 recommendation-reference selection.
  Test real macOS full screen/Spaces/Stage Manager before claiming support.

Official references:
[Track Display](https://support.serato.com/hc/en-us/articles/224968947-Track-Display),
[Ctrl+F global library search](https://support.serato.com/hc/en-us/articles/227625968-Navigating-and-Managing-Your-Library),
[keyboard shortcuts](https://support.serato.com/hc/en-us/articles/233087008-Keyboard-Shortcuts).

## Actual Mac test plan, outside an active performance

1. Install the test DMG. Open the AI page, verify cached local library count,
   prepare/read-only import and analyze the local collection if needed.
2. Open 4.0.0 with both decks empty. Enable live recognition; verify the
   current-session loaded state without Screen Recording. Grant Accessibility
   only if desired for supported search. Confirm Serato is running and its
   active session belongs to this launch; closed/stale sessions must not be shown.
3. Load a known local-library track to Deck 1 without playback. Verify
   identity and a labelled loaded/last-loaded reference, recommendations
   begin before playback, Deck 2 positively empty. Load Deck 2 and verify
   last-loaded row order. Replace/eject both decks separately; immediate state
   changes must not depend on layout or Screen Recording. Reload an identical
   track and verify row identity changes. Match duplicate title+artist only
   by exact current portable path. Restart Serato and verify old session is
   never used for recommendations.
4. Play only Deck 1 or Deck 2, swap, then play both. Confirm activeDeck
   identifies only the unique positively verified transport; never claims
   which of two playing decks is audible. Manual Deck 1/2 picks the requested
   verified reference even before playback; Auto returns to actual auto policy.
5. Switch extended, vertical and horizontal view live in both windowed and
   full-screen Serato. DB-loaded metadata should remain unchanged across views.
   Enable optional Screen Recording if desired for transport evidence. A temporarily unverified header/reference is visibly
   stale, not an invented ejection/load, and stale recommendations cannot
   auto-search. Check that same-song clipped artist/text does not falsely
   become a new load. Confirm recognition refreshes after the mode settles.
6. Repeat with stock and customized accents, missing/duplicate/ellipsized
   metadata, controller connected and not connected. If unavailable, use
   explicit status rather than claiming recognition.
7. Pin/drag/resize opacity and collapse/expand performance float without
   switching Spaces or intercepting playback. Check its reference selectors.
8. Click Copy & Search. Clipboard is exact title; if AX verified, title +
   artist appears in Serato's entire-library search. Otherwise report copy-only
   and do not type. Test a different active crate, focused settings/dialog,
   and unavailable permission. No deck loading/playback or metadata changes.
9. Test 4.0.1+ separately; 4.0.0 image geometry alone cannot certify other releases.

Current limitations: pure Swift checks and full native GUI compilation require
macOS/Codemagic. Actual compiled native package loaded-state query, current-session matching,
positive runtime capture/OCR, full-screen utility panel behavior and verified
AX search depend on live device tests. The underlying load/eject database
behavior was independently confirmed on the user’s real 4.0.0 Mac; the new
CLI is covered by synthetic WAL tests. Screenshot geometry checks alone do not establish those.
