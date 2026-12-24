# 0.3.9 Live device acceptance

Observed 4.0.0 regression: a replacement creates a new current-session load row while the former row may remain open; the old max-two-open-rows rule rejected both decks. The newest event of each deck must win, and a closed newest event must not resurrect an earlier orphan.

On the tested Mac, Control-F (not Command-F) selected the full library and selected the search text. Pasting the complete title and artist found the corresponding records. This is a measured observation, not a guarantee on an untested installation. The new route sends a non-destructive shortcut to the verified Serato PID and verifies the outline and filled All badge without OCR labels before pasting.

Acceptance:
- start with two loaded songs, play only deck 1, leave deck 2 queued; no recommendation on load alone.
- overlap, then let the previous deck go quiet while the other has signal; reference follows the signal; verify on extended, horizontal and vertical layouts, plus DJM-S11 when available. Channel signal does not prove external master output.
- verify search across English and Chinese UI, resizing/windowed/fullscreen, focused and empty input, All off/on; ensure no paste into an unrelated control.
- replace/eject a deck with stale open records; last valid load event wins; no stale identity.
- click AI then Back, Home and Skin at minimum window size and fullscreen; navigation remains visible.
- confirm 172 Python tests and added Swift regressions, offline AI smoke test, DMG checksum. Real recognition and paste are not passed merely by successful compilation.
- Native independent skin initialization is not implemented. Do not describe the existing prepared-reference beta as independent native skin support.

## Visual overlay beta

Apply local artwork independently of prepared native references. Test the dark-pixel mask over live text, cue colors, moving waveforms and scrolling lists; compare original appearance after closing. Theme recoloring only covers verified stock-blue deck borders/controls and broad selected rows; arbitrary track colors and waveform colors are excluded. Platter outer rings need verified circular geometry; center text is preserved. Dynamic regions limit opacity to protect incoming content and hide if positioning fails. Verify no overlay on another app, click-through, fullscreen, all three layouts, resized windows, switching Spaces, temporary hide during search, and CPU/latency with the AI overlay open. No files are written to the Serato installation. Do not claim the concept mockup is a measured device result.
