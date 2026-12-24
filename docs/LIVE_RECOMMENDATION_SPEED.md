# Demand-driven recommendation subprocess

Native live recommendations use one low-priority local Python helper per
current Serato session, started on the first confirmed reference query. It
waits on a local stdin pipe with no periodic polling, model inference or media
decoding; after five minutes without requests it exits. Closing DJ NB,
disabling observation or changing/ending the Serato session terminates it.
Status-only requests still use the previous one-shot entry point.

The helper retains one prepared metadata/index generation. It checks the local
cache, authorization and active snapshot file inode/size/mtime/ctime before
every request and after ranking, reloading on changes. Media file availability
and analyzed fingerprints are verified again for every returned match; no
audio bytes are read. A CategoryMemory caches completed-session history and asset fields, with
index/asset/session invalidation and bounded current-session reads. The four
result tabs share the same request; each returns at most 24 vetted tracks.
A changed index during a query is rejected, not silently reused. It accepts
strictly bounded newline JSON requests using the same options as one-shot.
The native client uses one request on its existing utility queue, validates the
response ID, discards stale generations, and has a 12-second transport timeout
with one bounded one-shot retry on failure. An explicitly ended session is
cancelled, not retried. No network or Serato database writes.

The resident process uses positive nice priority, single-thread BLAS, 120,000
track/192 MiB per-index-file limits, five-minute idle expiry and no cache of
media file stats. The memory limit is a bound on index inputs, not an exact
RSS guarantee. The actual signed macOS helper and native Swift integration
must be built and measured before performance claims.

Linux cloud synthetic benchmark (25,000 metadata tracks, empty placeholder
files to exercise path verification, 24 results, history disabled):
one-shot 2.167 s; resident first query 1.424 s; subsequent requests
0.802 / 0.671 / 0.775 s. Every response was identical to one-shot.
No protected music, AST decoding or macOS/PyInstaller startup was measured.

A subsequent integrated Linux fixture with 25,000 placeholder paths and 136,800 qualified history entries produced cold 3.939 s, warm .893/1.064/1.147 s, with exactly one history summary build. Both verified-empty decks trigger one metadata-only prewarm. Real Mac workload remains to be measured.
