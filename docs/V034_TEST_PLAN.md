# DJ NB 0.3.4 — 实机验收
0.3.3 confirmed the real Mac's 25,320 local metadata entries and loaded-deck
recommendations. Qt's AX tree only exposed its standard window even after
the documented Ctrl+F highlighted the All-library query. This build adds
an explicit visual search verification toggle, independent from Deck visual
recognition. Only on a Copy & Search click, with Screen Recording permission
and the same verified Serato 4.0.0 PID/main window, read the search toolbar
locally. Require Files/Prepare/History/All alignment, filled blue scope badge
and selection or empty caret, not raw coordinates. Paste title+artist only
after verification; preserve the title clipboard if unchanged. Never load or
play. When a custom theme or different localization prevents verification,
leave the copied title available for manual paste. No screenshots are saved.
Test: old nonempty query, empty query, main app and full-screen floating
panel, horizontal/vertical/extended, blocked focus, permission disabled.
Verify result text and search scope. Do not claim successful paste if OCR fails.
Folder file verification is a background low-priority metadata stat pass;
check count vs available for a deliberately absent synthetic fixture. Verify
mounted/unmounted authorized drive counts separately. Unanchored external
relative paths still remain unresolved. No UI, music or history leaves the Mac.
Independent native skinning and playback-state recognition remain unverified.
