# 0.3.5 expanded live-assistant test plan

## Fast, low-load current-deck recommendation
- Runtime native Swift reads Serato 4.0.0's current session and open Deck rows
  through SQLite read-only WAL; no repeated Python startup, no continuous
  screenshot/OCR on the verified DB route, no inference that a deck is playing.
- A resident low-priority JSON-lines helper starts on a confirmed deck query
  (or warms metadata once when both decks are verified empty). It holds one
  verified index generation, rechecks authorization/cache fingerprints and
  verifies each candidate file on every request. Idle CPU polling/AST decoding
  are absent. It expires after 5 minutes or when Serato/observation ends.
- One request supplies four independently labeled lists, so category switches
  do not launch a second ranking worker. AI uses real BPM speed adjustment,
  harmonic key, style, energy and valid cached AST, with history bonus <=3.
- Full-library synthetic source benchmark, 25,000 placeholder paths and 136,800
  historic rows: cold integrated query 3.939 s; warm queries .893, 1.064 and
  1.147 s; 24 AI / 24 new / 24 dormant with verified directional habit matches.
  This is Linux cloud test data, not actual Mac performance or mix quality.
  Real Serato workload, memory, delay and audio stability remain to be verified.

## Four lists and UI
- AI: show fit estimates, distinguish rule-based from actual AST evidence.
- Frequent transitions: directional adjacent qualifying closed-history deck
  loads in the same completed session, different decks, unique timestamp and
  >=30s dwell, count and last transition date. Not proof of audible mix.
- New tracks: last 15 days Serato time_added OR exact cached macOS file birth
  time, rechecked at presentation; only already-indexed, authorized, accessible
  songs that can be searched in Serato. No creation-date guess from mtime.
- Long unplayed: a known nonzero Serato play count and a qualifying last history
  time at least 30 days ago; elapsed days, capped count influence and fit.
  Unknown dates/zero counts are not silently labeled long-unplayed.
- Session count from qualified ended entries in exact verified current session.
  Avoid-repeat toggle excludes those paths; current open loads are not plays.
- No reference needed to browse new/unplayed categories; these show no AI score.
- Main desktop: horizontal Deck cards, four tabs, sidebar and personal memory.
  Compact floating panel: four tabs, up to 24 rows per category, smooth scrolling,
  opacity control, collapse to NB circle, full title + artist clipboard text.
- Auto-search: AX first; if unavailable, optional consented visual verification
  of exact Serato window's unique library toolbar, filled All scope (not just blue)
  and text selection/empty caret. Only on user Copy & Search click, no saved
  screenshots. Confirm paste where possible, otherwise leave full clipboard.
- No loading tracks or controlling playback.

## Real-device acceptance
1. Install the complete new DMG only after the user requests it and CI passes.
2. Compare authorized metadata vs physically available files after idle verify,
   and same-mount Serato All count. External-relative unknown paths stay unresolved.
3. Load/eject several references, switch layouts; measure warm latency and Serato
   audio comfort. No active playback claims from load rows.
4. Verify familiar history counts against actual local Serato history; new songs
   within 15 days and long-unplayed history/count; verify avoid-repeat on/off.
5. In full-screen, switch tabs without requery, scroll, collapse and reopen.
   Enable optional search visual permission and verify full title/artist paste
   for nonempty/empty fields and custom accent colors.
6. Independent stock native skin initialization is not yet verified; prepared
   image references and their reversible restoration are the only native route.
