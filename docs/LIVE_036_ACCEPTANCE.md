# DJ NB 0.3.6 live assistant candidate — hardware qualification pending

Independent stock skin initialization is deliberately deferred per the owner's
latest direction; do not present existing prepared-image/profile support as
independent stock initialization.

## Live changes

- Four actual-library categories each return up to 72 candidates, 12 per page;
  no fake records to fill pages. Strong style/tempo/harmony matches lead,
  broader credible transitions are explicitly labeled and ranked afterward.
- First history cold-load has a 5.5s bounded budget, warm 2.5s; complete new-song
  dates can be shown independently, and transient history failures retry at
  most twice for the same context. No continual full history scans.
- Default automatic local audio/style analysis, only after authorizing folders,
  while Serato is closed. Pauses on launch and resumes on exit. Manual pause
  persists. AST classification is broad and can abstain. No claimed genre
  accuracy until evaluated on real tracks. The actual playlist is read-only.
- Default taller resizable nonactivating overlay, 12 choices per page with
  scrolling, local embedded artwork read on a serial background queue only
  for visible verified paths. Missing cover uses a placeholder. No network art.
- Explicit Copy & Search locates toolbar scope, activates All, verifies
  selection and input focus, then sends the exact full title + artist to
  Serato's PID. No guessed global paste. Needs screen permission and on-device
  testing in all display modes and fullscreen.
- Current session exact completed played events (including short and repeat
  plays), up to 72; previous observed recommendation handoff shown separately.
  No fabricated history.
- Automatic reference never switches on a new loaded candidate, keeps the
  established reference through overlap. When mixer evidence is unavailable,
  confirmed transport is clearly distinguished from actual output. Visual
  playback requires explicit scoped permission and no recorded/persisted media.
- Optional DJM-S11 passive CoreMIDI: official v1.00 message mapping
  https://www.pioneerdj.com/-/media/pioneerdj/downloads/midi-mapping/djm-s11/djm-s11_midi_message_v100_e.pdf
  for two channel faders, crossfader and reverse switches. Only one uniquely
  identified S11 physical source accepted; no MIDI output or hardware changes.
  User confirms current input mapping, normal channel faders, and if applicable
  enabled standard crossfader assignment. Observe actual fader messages after
  confirmation. Disconnect/reverse/uncertainty invalidates appropriate evidence.
  A closed channel route is not the same as paused transport; positive play
  evidence plus allowed mixer route is an **inference**, not measurement of
  audible speaker output (FX tails, trims, external routing may differ).
  No claim of generic external mixer compatibility; actual S11 hardware
  endpoint identification, values and transition behavior must be tested.
  Keep previous reference / wait on uncertainty, never infer from last loaded.
  Other controllers and 4-deck hardware require separate qualification.

## Qualification (offstage)

1. Verify full AI bundle and Python/Swift tests, native install version, and
   run first launch on a Mac with existing authorized library. Test cold and
   warmed history; real file availability, no invalid art.
2. Confirm automatic analysis starts with Serato closed, pauses when launched,
   resumes after exit. Check no heavy inference during performance.
3. Test same style ordering and broad options, each category pagination,
   metadata confidence labels, no missing/unapproved files.
4. Test default panel capacity/resize/collapse/opacity and local album art,
   session list and previous track. Verify no focus stealing while Serato
   working in fullscreen. Test exact artist+title scope click/paste.
5. With S11 connected, enable passive monitor; confirm actual two-channel
   routing and use ordinary fader motions. Check A running, B loaded but not
   outputting; both during overlap; A channel closed with B routed/playing;
   repeat with standard crossfader. Reverse/unknown/disconnect must not cause
   guessed switches. Do not use in a formal performance before this check.

### Independent app and overlay appearance

- Fresh preferences: main and floating window use a light surface, dark text, red accent.
- Change the sun/moon control on the main toolbar and check all pages (including the skin editor); Serato preview itself remains its native colors.
- Change the overlay appearance from the panel header or app Settings; the other window must not change.
- Collapse/expand the floating circle, resize, change opacity and reopen the overlay. Its selected appearance must remain.
- Quit and reopen DJ NB: both independently saved appearance settings must persist. No change to Serato preferences or files is expected.
- Native colors, switches, focus and window appearance require macOS visual acceptance.

### Initial speed and genre guardrails

- Open DJ NB after granting music folders, then open Serato (also test reverse order). Start a confirmed track; the first content match must appear without waiting on a whole-history join, and full history tabs should populate afterwards.
- Measure time from verified playing-reference detection to first real recommendation with the real 25k-track library (cold and warm separately). Initial content ranking is intentionally provisional; do not describe a whole-library AI audio scan as instantaneous.
- Automatic and expanded lists must exclude reliably known distant primary genres even when BPM/key match. Explicit cross-style mode remains available. Weak or absent style evidence must not be presented as certain.
- Current, home, main recommendation, and floating recommendation rows must show style chips; unknown or low-confidence styles must be marked. Repeated style tags are not evidence that every edit is identical.
