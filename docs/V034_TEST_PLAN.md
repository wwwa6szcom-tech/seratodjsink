# DJ NB 0.3.5 — 实机验收
0.3.3 confirmed direct local metadata entries and loaded-deck recommendations. Qt's AX tree only exposed its standard window even after
the documented Ctrl+F highlighted the All-library query. This build adds
an explicit visual search verification toggle, independent from Deck visual
recognition. Only on a Copy & Search click, with Screen Recording permission
and the same verified Serato 4.0.0 PID/main window, read the search toolbar
locally. Require Files/Prepare/History/All alignment, filled scope badge independent of accent hue
and selection or empty caret, not raw coordinates. Paste title+artist only
after verification; keep full title + artist in the clipboard. Never load or
play. When a custom theme or different localization prevents verification,
leave the copied full query available for manual paste. No screenshots are saved.
Test: old nonempty query, empty query, main app and full-screen floating
panel, horizontal/vertical/extended, blocked focus, permission disabled.
Verify result text and search scope. Do not claim successful paste if OCR fails.
Folder file verification is a background low-priority metadata stat pass only when Serato is not running; cancels when Serato launches, and resumes after it exits;
check count vs available for a deliberately absent synthetic fixture. Verify
mounted/unmounted authorized drive counts separately. Unanchored external
relative paths still remain unresolved. No UI, music or history leaves the Mac.
Independent native skinning and playback-state recognition remain unverified.

Performance panel: verify every recommendation is visible by scrolling, the panel stays compact and nonactivating, and the clipboard includes the complete title and artist even when the label is truncated.

Native performance path uses read-only SQLite from Swift rather than a recurring Python process; no AX/OCR polling for verified Serato 4.0.0 DB state, coalesced quiet observations, slower fallback probe, low-priority ranking with single-threaded numerical kernels. No transport status inferred from a loaded record.
