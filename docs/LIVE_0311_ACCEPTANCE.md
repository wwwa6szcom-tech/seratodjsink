# DJ NB 0.3.11 — offstage acceptance / 实机验收

Use synthetic or authorized local tracks. Do not run a new build for the first time in a paid performance. The native skin adapter remains limited to already-prepared verified assets; no new native bootstrap, overlay, or Serato changes are claimed.

## Real hardware / 真实设备

1. Start Serato 4.0.0 and DJ NB away from a performance. Compare offline, then an attached DJM-S11 in two-deck extended, horizontal, and vertical views, fullscreen and windowed, light/dark or custom skins. Current session deck identities must follow verified loads; older open records must not reappear when a deck is reloaded.
2. Start track A (only left deck), then load and audition several B-side candidates. Check initial recommendation latency and verify candidate churn does not change the active reference just because play, clock, or pre-fader level is visible. A history marker is not a measurement of speaker output. Where actual mixer route is unavailable the display must communicate uncertainty.
3. While both decks are active, do a cue jump, scratch, or short loop. Verify that backward/discontinuous time does not alone declare the previous deck stopped. A rotating platter pointer can obscure digits, and colors may change as tracks approach the end. Check that manually choosing the reference remains available and immediately correctable.
4. If verified DJM-S11 mixer input is available, test channel faders with crossfader unused, then crossfader A/B assignment and transition. Test disconnect/reconnect, loss of fresh hardware evidence, both channels quiet, both channels overlapping and one deck audible while the other continues playing. Never infer external main output solely from a moving deck clock or a pre-fader meter.
5. Change playback speed (for example a 120 BPM song at about 128 BPM); compare displayed and recommendation target tempo. Test half/double-time matching, changes of musical section, reasonable cross-genre transitions and multiple remixes of the same song. Test actual current and recent history where available, without confusing unplayed auditions or duplicate reloads with confirmed transitions.
6. Compare AI picks, habits, new tracks, and dormant tracks. Cursor/focus should remain stable; do not use unavailable files, invent unknown styles or clone the same recording across recommendations. Verify automatic refresh after a real transition, and monitor CPU on an Apple Silicon Mac while Serato plays; no whole-library reindexing or model inference while playing.
7. In Serato select the global search badge and test copy-and-search from the performance panel; if the target is not safely verified, only copy and report the fallback. Confirm the intended title/artist, and verify no deck is loaded or played automatically.

## Automated checks / 自动验收

Unit regressions and offline full AI helper smoke tests run in Codemagic with a pinned macOS build host; the DMG and SHA-256 must pass verification. They do not replace hardware, fullscreen, latency, speaker output, or actual skin qualification.

本版测试使用匿名合成场景，不在公开源码中携带实机的曲库、历史记录或路径。实际演出数据只用于提炼识别与推荐规则。
